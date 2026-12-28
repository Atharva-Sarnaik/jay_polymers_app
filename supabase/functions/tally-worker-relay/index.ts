// ============================================================
// supabase/functions/tally-worker-relay/index.ts
// Authenticated outbound relay for the read-only company-side
// Windows Tally worker (Phase 5 — T11).
//
// Security contract:
// - Workers send a high-entropy bearer token; this function hashes
//   it with SHA-256 and forwards ONLY the hash to restricted
//   PostgreSQL RPCs (claim/renew/complete/fail/heartbeat).
// - Never exposes SUPABASE_SERVICE_ROLE_KEY or token_sha256.
// - Never executes arbitrary XML or write jobs in Phase 5.
// ============================================================
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const corsHeaders = {
  'Content-Type': 'application/json',
  'Cache-Control': 'no-store',
};

const READ_ONLY_STATUS_ALLOWLIST = new Set(['PENDING', 'FAILED', 'BLOCKED', 'UNCERTAIN']);

async function sha256Hex(input: string): Promise<string> {
  const bytes = new TextEncoder().encode(input);
  const digest = await crypto.subtle.digest('SHA-256', bytes);
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

function jsonResp(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: corsHeaders });
}

Deno.serve(async (req: Request) => {
  if (req.method !== 'POST') {
    return jsonResp({ error: 'Method not allowed' }, 405);
  }

  const authHeader = req.headers.get('authorization') ?? '';
  const match = authHeader.match(/^Bearer\s+(.+)$/i);
  const rawToken = match?.[1]?.trim() ?? '';
  if (rawToken.length < 16) {
    return jsonResp({ error: 'WORKER_UNAUTHORIZED: missing or invalid bearer token' }, 401);
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL') ?? '';
  const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
  if (!supabaseUrl || !serviceKey) {
    return jsonResp({ error: 'Relay backend configuration missing' }, 500);
  }

  const adminClient = createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const tokenHash = await sha256Hex(rawToken);
  const url = new URL(req.url);
  const action = url.pathname.split('/').filter(Boolean).pop() ?? '';

  let payload: Record<string, unknown> = {};
  try {
    const text = await req.text();
    if (text.trim().length > 0) {
      const parsed = JSON.parse(text);
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        payload = parsed as Record<string, unknown>;
      }
    }
  } catch {
    return jsonResp({ error: 'Invalid JSON request body' }, 400);
  }

  try {
    switch (action) {
      case 'heartbeat': {
        const { data, error } = await adminClient.rpc('heartbeat_tally_worker', {
          p_worker_token_sha256: tokenHash,
          p_expected_company_guid:
            typeof payload.expected_company_guid === 'string'
              ? payload.expected_company_guid
              : null,
        });
        if (error) return jsonResp({ error: error.message }, 403);
        return jsonResp(data ?? { ok: false });
      }

      case 'claim': {
        const leaseSeconds =
          typeof payload.lease_seconds === 'number' ? Math.trunc(payload.lease_seconds) : 120;
        const { data, error } = await adminClient.rpc('claim_tally_worker_job', {
          p_worker_token_sha256: tokenHash,
          p_lease_seconds: leaseSeconds,
          p_expected_company_guid:
            typeof payload.expected_company_guid === 'string'
              ? payload.expected_company_guid
              : null,
        });
        if (error) return jsonResp({ error: error.message }, 403);
        return jsonResp(data ?? { claimed: false });
      }

      case 'renew': {
        const jobId = typeof payload.job_id === 'string' ? payload.job_id : '';
        const claimGen =
          typeof payload.claim_generation === 'number' ? Math.trunc(payload.claim_generation) : -1;
        const leaseSeconds =
          typeof payload.lease_seconds === 'number' ? Math.trunc(payload.lease_seconds) : 120;
        if (!jobId || claimGen < 1) {
          return jsonResp({ error: 'job_id and positive claim_generation required' }, 400);
        }
        const { data, error } = await adminClient.rpc('renew_tally_worker_lease', {
          p_worker_token_sha256: tokenHash,
          p_job_id: jobId,
          p_claim_generation: claimGen,
          p_lease_seconds: leaseSeconds,
        });
        if (error) return jsonResp({ error: error.message }, 403);
        return jsonResp(data ?? { renewed: false });
      }

      case 'complete': {
        const jobId = typeof payload.job_id === 'string' ? payload.job_id : '';
        const claimGen =
          typeof payload.claim_generation === 'number' ? Math.trunc(payload.claim_generation) : -1;
        const result =
          payload.result && typeof payload.result === 'object' ? payload.result : {};
        if (!jobId || claimGen < 1) {
          return jsonResp({ error: 'job_id and positive claim_generation required' }, 400);
        }
        const { data, error } = await adminClient.rpc('complete_tally_worker_job', {
          p_worker_token_sha256: tokenHash,
          p_job_id: jobId,
          p_claim_generation: claimGen,
          p_result: result,
        });
        if (error) return jsonResp({ error: error.message }, 403);
        return jsonResp(data ?? { completed: false });
      }

      case 'fail': {
        const jobId = typeof payload.job_id === 'string' ? payload.job_id : '';
        const claimGen =
          typeof payload.claim_generation === 'number' ? Math.trunc(payload.claim_generation) : -1;
        const finalStatus =
          typeof payload.final_status === 'string'
            ? payload.final_status.trim().toUpperCase()
            : 'FAILED';
        if (!jobId || claimGen < 1 || !READ_ONLY_STATUS_ALLOWLIST.has(finalStatus)) {
          return jsonResp({ error: 'Invalid job_id, claim_generation, or final_status' }, 400);
        }
        const { data, error } = await adminClient.rpc('fail_tally_worker_job', {
          p_worker_token_sha256: tokenHash,
          p_job_id: jobId,
          p_claim_generation: claimGen,
          p_error: typeof payload.error === 'string' ? payload.error.slice(0, 500) : '',
          p_final_status: finalStatus,
        });
        if (error) return jsonResp({ error: error.message }, 403);
        return jsonResp(data ?? { updated: false });
      }

      default:
        return jsonResp({ error: `Unknown worker relay action: ${action}` }, 404);
    }
  } catch (err) {
    return jsonResp(
      { error: err instanceof Error ? err.message.slice(0, 300) : 'Relay error' },
      500,
    );
  }
});
