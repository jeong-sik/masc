// @vitest-environment jsdom

import { afterEach, expect, it, vi } from 'vitest'
import { readSignInEvent, signIn, type SignInEvent } from './sign-in'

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
    return Promise.resolve(new Response('{"accepted":true}', { status: 202, headers: { 'Content-Type': 'application/json' } }))
  }))

  const running = signIn({ service: 'made-up' }, { signal: controller.signal, fetchImpl, onEvent: (event) => { if (event.kind === 'started') begin() } })
  await begun
  controller.abort()

  expect(await running).toEqual({ kind: 'stopped' })
  expect(sent[0]).toBe('{"service":"made-up"}')
  expect(sent[1]).toContain('/login/l1/cancel')
  vi.unstubAllGlobals()
})

it('ends with the login the account is connected by, or with the reason it did not finish', async () => {
  const run = (text: string) => {
    const seen: SignInEvent[] = []
    const fetchImpl = vi.fn<typeof fetch>(async () => new Response(text, { headers: { 'Content-Type': 'text/event-stream' } }))
    return signIn({ account: 'a' }, { signal: new AbortController().signal, fetchImpl, onEvent: (event) => seen.push(event) }).then((end) => ({ end, seen }))
  }

  const done = await run(frames(['started', { login_id: 'l1' }], ['device_code', { code: 'AB-12' }], ['input_ready', {}], ['complete', { login_id: 'l1' }]))
  expect(done).toEqual({ end: { kind: 'done', id: 'l1' }, seen: [{ kind: 'started', id: 'l1' }, { kind: 'code', code: 'AB-12' }, { kind: 'delivered' }] })
  expect((await run(frames(['started', { login_id: 'l1' }], ['error', { message: 'cancelled there' }]))).end).toEqual({ kind: 'failed', message: 'cancelled there' })
  expect((await run('')).end).toEqual({ kind: 'failed', message: '' })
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
  expect(await endAs(saying('running'))).toEqual({ kind: 'unheard' })
  expect(await endAs(new Response('{}', { status: 502 }))).toEqual({ kind: 'unheard' })
})
