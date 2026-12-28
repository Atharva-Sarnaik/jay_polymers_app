import { publishDocument } from '../../supabase/functions/generate-invoice/publish.ts'
import { strict as assert } from 'node:assert'

Deno.test('A failed publication resumes the original file and never replaces it', async () => {
  const original = globalThis.fetch
  const config = {
    SUPABASE_URL: 'http://127.0.0.1:54321',
    SUPABASE_ANON_KEY: 'local-test',
    SUPABASE_SERVICE_ROLE_KEY: 'local-service',
  }
  const previous = new Map(
    Object.keys(config).map((key) => [key, Deno.env.get(key)]),
  )
  let state = 'REVIEW'
  let uploads = 0
  let publishes = 0
  const hashes: string[] = []
  const invoke = () =>
    publishDocument(
      new Request('http://localhost', {
        method: 'POST',
        headers: { Authorization: 'Bearer synthetic' },
        body: JSON.stringify({
          order_id: 'order',
          revision: 1,
          job_id: 'job',
          document: btoa('%PDF-original'),
        }),
      }),
    )
  try {
    for (const [key, value] of Object.entries(config)) Deno.env.set(key, value)
    globalThis.fetch = async (input, init) => {
      const req = new Request(input, init)
      const path = new URL(req.url).pathname
      if (path === '/auth/v1/user') return Response.json({ id: 'actor' })
      if (path.endsWith('/rpc/issue_invoice')) {
        return Response.json({ id: 'job', order_id: 'order', state })
      }
      if (path.endsWith('/rpc/publish_invoice')) {
        hashes.push((await req.json()).p_hash)
        if (++publishes === 1) {
          return Response.json({ message: 'lost connection' }, { status: 400 })
        }
        state = 'READY'
        return Response.json('invoices/order_job.pdf')
      }
      if (path.endsWith('/invoices/invoices/order_job.pdf')) {
        if (req.method === 'GET') return new Response('%PDF-original')
        assert.equal(req.headers.get('x-upsert'), 'false')
        if (++uploads === 1) return Response.json({ Key: 'original' })
        return Response.json(
          { message: 'already exists', error: 'Duplicate' },
          { status: 409 },
        )
      }
      throw new Error('Unexpected request ' + path)
    }
    assert.equal((await invoke()).status, 409)
    assert.equal(uploads, 0)
    state = 'PDF_PENDING'
    assert.equal((await invoke()).status, 500)
    assert.equal(publishes, 1)
    assert.equal((await invoke()).status, 200)
    assert.equal((await invoke()).status, 200)
    assert.equal(uploads, 2)
    assert.equal(new Set(hashes).size, 1)
    assert.match(hashes[0], /^[a-f0-9]{64}$/)
  } finally {
    globalThis.fetch = original
    for (const [key, value] of previous) {
      if (value === undefined) Deno.env.delete(key)
      else Deno.env.set(key, value)
    }
  }
})
