import { afterEach, describe, expect, it, vi } from 'vitest'
import { post } from './core'

// lib/server/server_refusal.ml answers {"error": "<sentence>", "code": "<code>"}.
describe('server refusal bodies (top-level code)', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
  })

  const refuse = (body: string, status = 422) =>
    new Response(body, {
      status,
      statusText: 'Unprocessable Entity',
      headers: { 'Content-Type': 'application/json' },
    })

  it('keeps the top-level code from Server_refusal.json bodies', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue(
        refuse(
          '{"error":"workspace snapshot is not the published head","code":"workspace_precondition_failed"}',
        ),
      ),
    )
    await expect(post('/api/v1/published-artifacts/x/sections', {})).rejects.toMatchObject({
      name: 'ApiRequestError',
      status: 422,
      errorCode: 'workspace_precondition_failed',
      detail: 'workspace snapshot is not the published head',
    })
  })
})
