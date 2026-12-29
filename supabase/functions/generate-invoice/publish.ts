// Publish the shared Flutter renderer's original. No numbering or voucher writes here.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const headers = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers':
    'authorization, x-client-info, apikey, content-type',
  'Content-Type': 'application/json',
}
export async function publishDocument(req: Request) {
  const reply = (status: number, data: unknown) =>
    new Response(JSON.stringify(data), { status, headers })
  if (req.method === 'OPTIONS') return new Response('ok', { headers })
  if (req.method !== 'POST') return reply(405, {})
  try {
    const url = Deno.env.get('SUPABASE_URL')!
    const auth = req.headers.get('Authorization') ?? ''
    if (!auth) return reply(401, {})
    const caller = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: auth } },
    })
    const { data: { user } } = await caller.auth.getUser(
      auth.replace(/^Bearer /i, ''),
    )
    if (!user) return reply(401, {})
    const { order_id, revision, job_id, document } = await req.json()
    // Caller-scoped RPC requires an active accountant/admin and the original revision.
    const { data: job, error } = await caller.rpc('issue_invoice', {
      p_order: order_id,
      p_revision: revision,
      p_mode: null,
      p_version: null,
    })
    if (
      error || !job || job.id !== job_id ||
      (job.snapshot?.requires_day === true && !job.snapshot?.ledger_day) ||
      !['PDF_PENDING', 'READY'].includes(job.state)
    ) {
      return reply(409, { error: 'No confirmed invoice for this revision' })
    }
    const db = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
    const bucket = db.storage.from('invoices')
    const path = `invoices/${job.order_id}_${job.id}.pdf`
    let expected: Uint8Array | undefined
    if (job.state === 'PDF_PENDING') {
      const bytes = Uint8Array.from(atob(document), (c) => c.charCodeAt(0))
      if (new TextDecoder().decode(bytes.slice(0, 5)) !== '%PDF-') {
        return reply(400, {})
      }
      const { error: upload } = await bucket.upload(path, bytes, {
        contentType: 'application/pdf',
        upsert: false,
      })
      if (!upload) expected = bytes
      if (upload && !/duplicate|already exists/i.test(upload.message)) {
        throw upload
      }
    }
    // Resume a crashed upload from the original object, never replace it.
    const { data: pdf, error: read } = await bucket.download(path)
    if (read || !pdf) throw read
    const saved = new Uint8Array(await pdf.arrayBuffer())
    if (
      expected &&
      (expected.length !== saved.length ||
        expected.some((v, i) => saved[i] !== v))
    ) {
      throw new Error('Upload integrity check failed')
    }
    if (new TextDecoder().decode(saved.slice(0, 5)) !== '%PDF-') {
      throw new Error('Invalid original')
    }
    const digest = await crypto.subtle.digest('SHA-256', saved)
    const hash = Array.from(
      new Uint8Array(digest),
      (x) => x.toString(16).padStart(2, '0'),
    ).join('')
    const { data: invoice_url, error: publish } = await db.rpc(
      'publish_invoice',
      {
        p_order: job.order_id,
        p_hash: hash,
        p_actor: user.id,
      },
    )
    if (publish) throw publish
    return reply(200, { invoice_url })
  } catch {
    return reply(500, { error: 'Document publication failed. Retry the PDF.' })
  }
}
