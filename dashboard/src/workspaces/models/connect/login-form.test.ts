import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { html } from '../../../lib/html'
import { fakeLineServer } from '../../../test-support/model-line'
import { makeSettings, makeView } from '../../../test-support/model-settings'
import { ModelsContext } from '../models-view'
import { createSaveLine } from '../save-line'
import { createConnectFlow, type FlowServer } from './connect-flow'
import { LoginForm } from './login-form'
import { signIn, type LoginInput } from './sign-in'

const ROW = 'service/made-up'
const unused = () => { throw new Error('a login that goes on asks nothing else of the server') }

/** A login whose server sends the events of `server_setup_account_login.ml`, one at a time. */
function begin() {
  let stream: ReadableStreamDefaultController<Uint8Array> | null = null
  const body = new ReadableStream<Uint8Array>({ start: (controller) => { stream = controller } })
  const fetchImpl = vi.fn<typeof fetch>(async () => new Response(body, { headers: { 'Content-Type': 'text/event-stream' } }))
  const settings = fakeLineServer(makeSettings())
  const say = vi.fn<FlowServer['say']>(async () => null)
  const flow = createConnectFlow({
    stored: settings.stored, save: settings.save, line: createSaveLine(settings), say,
    connect: unused, replaceKey: unused, check: unused,
    signIn: (who, options) => signIn(who, { ...options, fetchImpl }),
  }, { onChanged: () => {}, onFailed: () => {}, onMissed: () => {} })
  function Scene() {
    const phase = flow.rows.value.get(ROW)?.phase
    return html`<${ModelsContext.Provider} value=${makeView(makeSettings())}><${LoginForm}
      press="Sign in" login=${phase?.kind === 'signing_in' ? phase.login : null} outcome=${null}
      onStart=${() => { void flow.signInAgain(ROW, 'a') }} onSay=${(input: LoginInput) => { void flow.say(ROW, input) }} onStop=${() => {}}
    /><//>`
  }
  render(html`<${Scene} />`)
  const sends = (name: string, data: unknown) => act(async () => {
    stream?.enqueue(new TextEncoder().encode(`event: ${name}\ndata: ${JSON.stringify(data)}\n\n`))
    await new Promise((resolve) => { setTimeout(resolve) })
  })
  return { say, sends, close: () => flow.close() }
}

const field = () => screen.queryByRole<HTMLInputElement>('textbox')
const write = (line: string) => act(async () => {
  const input = field()
  if (!input?.form) throw new Error('there is no field')
  input.value = line
  fireEvent.submit(input.form)
})

const lines = (say: { readonly mock: { readonly calls: readonly (readonly [string, LoginInput])[] } }) => say.mock.calls.map(([, input]) => (input.kind === 'text' ? input.text : input.key))

afterEach(cleanup)

it('takes a line from the start of a login, the next one once that has reached the program, and none after a device code', async () => {
  const { say, sends, close } = begin()
  await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Sign in' })) })
  expect(field()).toBeNull()

  await sends('started', { login_id: 'l1', integration_id: 'made-up', status: 'running', invocation_verified: false })
  // The pipe of the program is cut anywhere, not at the end of a line.
  await sends('output', { stream: 'stdout', text: 'Opening the browser\nPaste the co' })
  await sends('output', { stream: 'stdout', text: 'de here > ' })
  expect(screen.getByText(/Opening the browser/).textContent).toBe('Opening the browser\nPaste the code here > ')

  await write('made-up-code')
  await write('too-early')
  expect(lines(say)).toEqual(['made-up-code'])
  await sends('input_ready', {})
  await write('another-code')
  expect(lines(say)).toEqual(['made-up-code', 'another-code'])

  await sends('device_code', { login_id: 'l1', code: 'WDJB-MJHT' })
  expect(field()).toBeNull()
  close()
})

it('keeps a line that was not sent in its field, and says nothing of the kind once the line has reached the program', async () => {
  const answers: ((why: string | null) => void)[] = []
  const { say, sends, close } = begin()
  say.mockImplementation(() => new Promise((resolve) => { answers.push(resolve) }))
  await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Sign in' })) })
  await sends('started', { login_id: 'l1', integration_id: 'made-up', status: 'running', invocation_verified: false })

  await write('made-up-code')
  await act(async () => { answers[0]?.('the server is busy') })
  expect(screen.getByRole('alert').textContent).toContain('the server is busy')
  expect(field()?.value).toBe('made-up-code')

  // The server can say that it has arrived before it answers the press, and that answer can be lost.
  await write('made-up-code')
  await sends('input_ready', {})
  expect(field()?.value).toBe('')
  await act(async () => { answers[1]?.('the connection was cut') })
  expect(screen.queryByRole('alert')).toBeNull()
  close()
})
