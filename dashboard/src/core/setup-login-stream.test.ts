// @vitest-environment jsdom
import { expect, it, vi } from 'vitest'
import { streamSetupAccountLogin } from './setup-login-stream'

const running = { login_id: 'one', integration_id: 'provider-1', status: 'running', invocation_verified: false }
const linked = { ...running, account: 'linked', status: 'complete', authentication: 'login_completed' }
const event = (name: string, body: unknown) =>
  `event: ${name}\ndata: ${typeof body === 'string' ? body : JSON.stringify(body)}\n\n`

async function observe(text: string) {
  const callbacks = {
    onComplete: vi.fn(), onStarted: vi.fn(), onInputReady: vi.fn(),
    onError: vi.fn(), onAuthUrl: vi.fn(), onDeviceCode: vi.fn(),
  }
  const fetchImpl = vi.fn<typeof fetch>(async () =>
    new Response(text, { headers: { 'Content-Type': 'text/event-stream' } }))
  const outcome = await streamSetupAccountLogin({ integrationId: running.integration_id, callbacks, fetchImpl })
  expect(fetchImpl).toHaveBeenCalledOnce()
  return { outcome, ...callbacks }
}

it('accepts one linked account and stops listening after its terminal receipt', async () => {
  const result = await observe(event('started', running) + event('input_ready', {})
    + event('complete', linked) + event('complete', linked) + event('input_ready', {}))
  expect(result.outcome).toEqual({ terminal: true, completed: true, loginId: 'one', error: null })
  expect(result.onComplete).toHaveBeenCalledExactlyOnceWith({
    loginId: 'one', integrationId: 'provider-1', status: 'complete', accountRef: 'one', authentication: 'login_completed',
  })
  expect(result.onInputReady).toHaveBeenCalledOnce()
  expect(result.onError).not.toHaveBeenCalled()
})

it.each([
  event('complete', {}),
  event('complete', '{'),
  event('complete', JSON.stringify(linked).replace('{', '{"login_id":"two",')),
  event('complete', { ...linked, login_id: 'two' }),
  event('complete', { ...linked, integration_id: 'provider-2' }),
  event('complete', { ...linked, authentication: 'verified' }),
  event('complete', { ...linked, status: 'running' }),
  event('complete', { ...linked, error: 'not saved' }),
  event('complete', { ...linked, invocation_verified: true }),
  event('complete', { ...linked, account: 'keyring_host' }),
  event('complete', { ...linked, account_ref: 'somebody-else' }),
  event('complete', { ...linked, authentication: undefined }),
  event('complete', { ...linked, account: undefined }),
  event('started', { ...running, login_id: 'two' }),
  event('error', { ...linked, message: 'rejected' }),
  event('input_ready', { login_id: 'two' }),
  event('input_ready', 'false'),
  event('auth_url', { login_id: 'two', url: 'https://example.test/login' }),
  event('device_code', { login_id: 'two', code: 'TEST' }),
])('keeps the original ID and stops processing after a conflicting event %#', async text => {
  const result = await observe(event('started', running) + text + event('complete', linked))
  expect(result.outcome).toMatchObject({ terminal: false, completed: false, loginId: 'one' })
  expect(result.onStarted).toHaveBeenCalledOnce()
  expect(result.onError).toHaveBeenCalledOnce()
  for (const callback of [result.onComplete, result.onAuthUrl, result.onDeviceCode, result.onInputReady]) {
    expect(callback).not.toHaveBeenCalled()
  }
})

it('requires a matching start before a completion and accepts a failure during startup', async () => {
  const unannounced = await observe(event('complete', linked))
  expect(unannounced.outcome).toMatchObject({ terminal: false, completed: false, loginId: null })
  expect(unannounced.onComplete).not.toHaveBeenCalled()
  const failed = await observe(event('error', { ...running, status: 'failed', message: 'could not start' }))
  expect(failed.outcome).toEqual({ terminal: true, completed: false, loginId: 'one', error: 'could not start' })
  expect(failed.onComplete).not.toHaveBeenCalled()
  expect(failed.onError).toHaveBeenCalledWith('could not start', expect.objectContaining({ loginId: 'one', status: 'failed' }))
})
