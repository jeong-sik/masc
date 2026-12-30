// @vitest-environment jsdom

import { afterEach, expect, it, vi } from 'vitest'
import { resolveCopy } from '../../../lib/copy'
import { cancelSetupLogin } from '../../../core/setup-login-stream'
import { readSignInEvent, sayTo, signIn, type SignInEvent } from './sign-in'
import { OVERTAKEN } from './the-account-shown'

const frames = (...events: readonly (readonly [string, unknown])[]) =>
  events.map(([name, data]) => `event: ${name}\ndata: ${JSON.stringify(data)}\n\n`).join('')

afterEach(() => vi.restoreAllMocks())

it('takes the page only where a browser may open it', () => {
  expect(readSignInEvent('auth_url', '{"url":"https://login.example.test/x"}')).toEqual({ kind: 'page', url: 'https://login.example.test/x' })
  expect(readSignInEvent('auth_url', '{"url":"javascript:alert(1)"}')).toBeNull()
  expect(readSignInEvent('complete', '{"status":"complete"}')).toBeNull()
})

it('tells the server to end the login that is out when it is stopped', async () => {
  const controller = new AbortController()
  const sent: string[] = []
  let begin = () => {}
  const begun = new Promise<void>((resolve) => { begin = resolve })
  const fetchImpl = vi.fn<typeof fetch>((_url, init) => {
    sent.push(String(init?.body))
    const body = new ReadableStream<Uint8Array>({
      start: (stream) => stream.enqueue(new TextEncoder().encode(frames(['started', { login_id: 'l1' }]))),
    })
    return Promise.resolve(new Response(body, { headers: { 'Content-Type': 'text/event-stream' } }))
  })
  vi.stubGlobal('fetch', vi.fn<typeof fetch>((url) => {
    sent.push(String(url))
    return Promise.resolve(new Response('{"accepted":true,"login_id":"l1","action":"cancel"}', { status: 202, headers: { 'Content-Type': 'application/json' } }))
  }))

  const running = signIn({ service: 'made-up' }, { signal: controller.signal, fetchImpl, onEvent: (event) => { if (event.kind === 'started') begin() } })
  await begun
  controller.abort()

  expect(await running).toEqual({ kind: 'stopped' })
  expect(sent[0]).toBe('{"service":"made-up"}')
  expect(sent[1]).toContain('/login/l1/cancel')
  vi.unstubAllGlobals()
})

it('binds admission to the requested login and action, and distinguishes a refusal from lost admission', async () => {
  const input = { accepted: true, login_id: 'l1', action: 'input' }
  const cancel = { ...input, action: 'cancel' }
  const send = () => sayTo('l1', { kind: 'key', key: 'enter' })
  const response = vi.fn<typeof fetch>()
  vi.stubGlobal('fetch', response)
  try {
    for (const body of [{}, { accepted: true }, { ...input, accepted: false }, { ...input, login_id: 'other' },
      { ...input, error: 'contradiction' }, cancel]) {
      response.mockResolvedValueOnce(Response.json(body, { status: 202 }))
      expect(await send()).toEqual({ kind: 'unconfirmed' })
    }
    for (const status of [200, 503]) {
      response.mockResolvedValueOnce(Response.json(input, { status }))
      expect(await send()).toEqual({ kind: 'unconfirmed' })
    }
    response.mockResolvedValueOnce(Response.json({ message: 'busy' }, { status: 409 }))
    expect((await send())?.kind).toBe('not_sent')
    response.mockResolvedValueOnce(Response.json(input, { status: 202 }))
    expect(await send()).toBeNull()
    response.mockResolvedValueOnce(Response.json(input, { status: 202 }))
    expect(await cancelSetupLogin('l1')).toEqual({ kind: 'unconfirmed' })
    response.mockResolvedValueOnce(Response.json(cancel, { status: 202 }))
    expect(await cancelSetupLogin('l1')).toEqual({ kind: 'accepted' })
  } finally {
    vi.unstubAllGlobals()
  }
})

it('ends with the login the account is connected by, or with the reason it did not finish', async () => {
  const run = (text: string) => {
    const seen: SignInEvent[] = []
    const fetchImpl = vi.fn<typeof fetch>(async () => new Response(text, { headers: { 'Content-Type': 'text/event-stream' } }))
    return signIn({ account: 'a', scopeId: null }, { signal: new AbortController().signal, fetchImpl, onEvent: (event) => seen.push(event) }).then((end) => ({ end, seen }))
  }

  const done = await run(frames(['started', { login_id: 'l1' }], ['device_code', { code: 'AB-12' }], ['input_ready', {}], ['complete', { login_id: 'l1' }]))
  expect(done).toEqual({ end: { kind: 'done', id: 'l1' }, seen: [{ kind: 'started', id: 'l1' }, { kind: 'code', code: 'AB-12' }, { kind: 'delivered' }] })
  expect((await run(frames(['started', { login_id: 'l1' }], ['error', { message: 'cancelled there' }]))).end).toEqual({ kind: 'failed', message: 'cancelled there' })
  expect((await run('')).end).toEqual({ kind: 'failed', message: '' })
})

it('says which login of the account it is for, and why the server refused another one', async () => {
  const fetchImpl = vi.fn<typeof fetch>(async () => Response.json({ error: 'for the log', code: 'runtime_account_changed' }, { status: 409 }))
  const end = await signIn({ account: 'a', scopeId: 's1' }, { signal: new AbortController().signal, fetchImpl, onEvent: () => {} })
  expect(JSON.parse(String(fetchImpl.mock.calls[0]?.[1]?.body))).toEqual({ integration_id: 'a', expected_scope_id: 's1' })
  expect(end).toEqual({ kind: 'failed', message: resolveCopy(OVERTAKEN) })
})

it('asks the server how a login ended when the connection was cut before it said so', async () => {
  const endAs = (record: Response) => {
    const fetchImpl = vi.fn<typeof fetch>(async (url) => String(url).endsWith('/login/l1')
      ? record
      : new Response(frames(['started', { login_id: 'l1' }]), { headers: { 'Content-Type': 'text/event-stream' } }))
    return signIn({ service: 'made-up' }, { signal: new AbortController().signal, fetchImpl, onEvent: () => {} })
  }
  const saying = (status: string) => Response.json({ login_id: 'l1', status })

  expect(await endAs(saying('complete'))).toEqual({ kind: 'done', id: 'l1' })
  expect(await endAs(saying('interrupted'))).toEqual({ kind: 'failed', message: '' })
  expect(await endAs(Response.json({ login_id: 'other', status: 'complete' }))).toEqual({ kind: 'unheard' })
  expect(await endAs(saying('running'))).toEqual({ kind: 'unheard' })
  expect(await endAs(new Response('{}', { status: 502 }))).toEqual({ kind: 'unheard' })
})
