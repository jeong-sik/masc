// @vitest-environment jsdom

import { afterEach, expect, it, vi } from 'vitest'
import { resolveCopy } from '../../../lib/copy'
import { cancelSetupLogin } from '../../../core/setup-login-stream'
import { sayTo, signIn, type SignInEvent } from './sign-in'
import { OVERTAKEN } from './the-account-shown'

const frames = (...events: readonly (readonly [string, unknown])[]) =>
  events.map(([name, data]) => `event: ${name}\ndata: ${JSON.stringify(data)}\n\n`).join('')

afterEach(() => vi.restoreAllMocks())

const started = {
  login_id: 'l1', integration_id: 'made-up', status: 'running', invocation_verified: false, account_ref: 'host-1',
}
const complete = { ...started, status: 'complete', authentication: 'authenticated' }

it('takes a page and a delivered input only from the active login', async () => {
  for (const [name, data] of [
    ['started', { ...started, login_id: 'other' }],
    ['auth_url', { url: 'https://login.example.test/x', login_id: 'other' }],
    ['auth_url', { url: 'javascript:alert(1)', login_id: 'l1' }],
    ['device_code', { code: 'AB-12', login_id: 'other' }],
    ['input_ready', { login_id: 'other' }],
    ['complete', { ...complete, account_ref: 'unrelated' }],
    ['complete', { ...complete, integration_id: 'other' }],
    ['complete', { ...complete, login_id: 'other' }],
  ] as const) {
    const seen: SignInEvent[] = []
    const fetchImpl = vi.fn<typeof fetch>(async url => String(url).endsWith('/login/l1')
      ? Response.json(started)
      : new Response(frames(['started', started], [name, data], ['complete', complete]),
        { headers: { 'Content-Type': 'text/event-stream' } }))
    const end = await signIn({ service: 'made-up' }, {
      signal: new AbortController().signal, fetchImpl, onEvent: e => seen.push(e),
    })
    expect(seen).toEqual([{ kind: 'started', id: 'l1' }])
    expect(end).toEqual({ kind: 'unheard' })
    expect(String(fetchImpl.mock.calls.at(-1)?.[0])).toContain('/login/l1')
  }
})

it('tells the server to end the login that is out when it is stopped', async () => {
  const controller = new AbortController()
  const sent: string[] = []
  let begin = () => {}
  const begun = new Promise<void>((resolve) => { begin = resolve })
  const fetchImpl = vi.fn<typeof fetch>((_url, init) => {
    sent.push(String(init?.body))
    const body = new ReadableStream<Uint8Array>({
      start: (stream) => stream.enqueue(new TextEncoder().encode(frames(['started', started]))),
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
    return signIn({ account: 'a', scopeId: null, revision: 'r1' }, { signal: new AbortController().signal, fetchImpl, onEvent: (event) => seen.push(event) }).then((end) => ({ end, seen }))
  }

  const row = { ...started, integration_id: 'a' }
  const done = await run(frames(
    ['started', row], ['auth_url', { login_id: 'l1', url: 'https://login.example.test/x' }],
    ['device_code', { login_id: 'l1', code: 'AB-12' }], ['input_ready', {}],
    ['complete', { ...complete, integration_id: 'a' }],
  ))
  expect(done).toEqual({ end: { kind: 'done', id: 'l1' },
    seen: [{ kind: 'started', id: 'l1' }, { kind: 'page', url: 'https://login.example.test/x' },
      { kind: 'code', code: 'AB-12' }, { kind: 'delivered' }] })
  const failure = { ...row, status: 'cancelled', message: 'cancelled there' }
  expect((await run(frames(['started', row], ['error', failure]))).end).toEqual({ kind: 'failed', message: 'cancelled there' })
  expect((await run('')).end).toEqual({ kind: 'unheard' })
})

it.each(['runtime_account_changed', 'revision_conflict'])('sends the selected login and refuses %s', async (code) => {
  const fetchImpl = vi.fn<typeof fetch>(async () => Response.json({ error: 'for the log', code }, { status: 409 }))
  const end = await signIn({ account: 'a', scopeId: 's1', revision: 'r1' }, { signal: new AbortController().signal, fetchImpl, onEvent: () => {} })
  expect(JSON.parse(String(fetchImpl.mock.calls[0]?.[1]?.body))).toEqual({ integration_id: 'a', expected_scope_id: 's1', expected_revision: 'r1' })
  expect(end).toEqual({ kind: 'failed', message: resolveCopy(OVERTAKEN) })
})

it('keeps an ambiguous start unknown and sends no second login', async () => {
  for (const status of [200, 408, 502]) {
    const fetchImpl = vi.fn<typeof fetch>(async () => new Response('{}', { status }))
    const end = await signIn({ account: 'a', revision: 'r1', scopeId: null }, {
      signal: new AbortController().signal, fetchImpl, onEvent: vi.fn(),
    })
    expect(end).toEqual({ kind: 'unheard' })
    expect(fetchImpl).toHaveBeenCalledTimes(1)
    expect(JSON.parse(String(fetchImpl.mock.calls[0]?.[1]?.body))).toEqual({ integration_id: 'a', expected_revision: 'r1' })
  }
})

it('asks the server how a login ended when the connection was cut before it said so', async () => {
  const endAs = (record: Response) => {
    const fetchImpl = vi.fn<typeof fetch>(async (url) => String(url).endsWith('/login/l1')
      ? record
      : new Response(frames(['started', started]), { headers: { 'Content-Type': 'text/event-stream' } }))
    return signIn({ service: 'made-up' }, { signal: new AbortController().signal, fetchImpl, onEvent: () => {} })
  }
  const saying = (status: string) => Response.json(status === 'complete' ? complete : { ...started, status })

  expect(await endAs(saying('complete'))).toEqual({ kind: 'done', id: 'l1' })
  expect(await endAs(saying('interrupted'))).toEqual({ kind: 'failed', message: '' })
  for (const value of [
    { ...complete, login_id: 'other' }, { ...complete, integration_id: 'other' },
    { ...complete, account_ref: 'other' }, { ...complete, account: 'linked' },
    { ...complete, invocation_verified: true }, { ...started, status: 'complete' },
  ]) expect(await endAs(Response.json(value))).toEqual({ kind: 'unheard' })
  const duplicate = JSON.stringify(complete).replace('{', '{"status":"running",')
  expect(await endAs(new Response(duplicate))).toEqual({ kind: 'unheard' })
  expect(await endAs(saying('running'))).toEqual({ kind: 'unheard' })
  expect(await endAs(new Response('{}', { status: 502 }))).toEqual({ kind: 'unheard' })
})
