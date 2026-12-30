import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { html } from '../../../lib/html'
import { fakeLineServer } from '../../../test-support/model-line'
import { makeAccount, makeService, makeSettings, makeView } from '../../../test-support/model-settings'
import { ModelsContext } from '../models-view'
import { createSaveLine } from '../save-line'
import { createConnectFlow, type FlowServer } from './connect-flow'
import { LoginForm } from './login-form'
import { signIn, type LoginInput } from './sign-in'

const ROW = 'service/made-up'
const account = 'a'
const started = {
  login_id: 'l1', integration_id: account, status: 'running', invocation_verified: false, account_ref: 'host-account',
}
const unused = () => { throw new Error('a login that goes on asks nothing else of the server') }

/** A login whose server sends the events of `server_setup_account_login.ml`, one at a time. */
function begin() {
  let stream: ReadableStreamDefaultController<Uint8Array> | null = null
  const body = new ReadableStream<Uint8Array>({ start: (controller) => { stream = controller } })
  const fetchImpl = vi.fn<typeof fetch>(async () => new Response(body, { headers: { 'Content-Type': 'text/event-stream' } }))
  const selected = makeSettings({ services: [makeService('made-up', [makeAccount(account, 0)])] })
  const settings = fakeLineServer(selected)
  const say = vi.fn<FlowServer['say']>(async () => null)
  const flow = createConnectFlow({
    stored: settings.stored, reread: settings.reread, save: settings.save, line: createSaveLine(settings), say,
    connect: unused, replaceKey: unused, check: unused,
    signIn: (who, options) => signIn(who, { ...options, fetchImpl }),
  }, { onChanged: () => {}, onFailed: () => {}, onMissed: () => {} })
  function Scene() {
    const phase = flow.rows.value.get(ROW)?.phase
    return html`<${ModelsContext.Provider} value=${makeView(selected)}><${LoginForm}
      press="Sign in" login=${phase?.kind === 'signing_in' ? phase.login : null} outcome=${null}
      onStart=${() => { void flow.signInAgain(ROW, account, selected) }} onSay=${(input: LoginInput) => { void flow.say(ROW, input) }} onStop=${() => {}}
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

const text = (line: string) => ['l1', { kind: 'text', text: line }]
const key = (name: string) => ['l1', { kind: 'key', key: name }]
const press = (name: string, more = {}) => act(async () => { fireEvent.keyDown(screen.getByText(/A made-up menu/), { key: name, ...more }) })

afterEach(cleanup)

it('offers a reported page as a manual link without sending a line or opening a window', async () => {
  const { say, sends, close } = begin()
  const open = vi.spyOn(window, 'open').mockReturnValue(null)
  try {
    await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Sign in' })) })
    await sends('started', started)
    const url = 'https://login.example.test/start?state=example'
    await sends('output', { stream: 'stdout', text: url })
    expect(screen.queryByRole('link')).toBeNull()
    await sends('auth_url', { login_id: 'l1', url })
    const link = screen.getByRole<HTMLAnchorElement>('link', { name: /login\.example\.test/ })
    expect(link.href).toBe(url)
    expect(link.target).toBe('_blank')
    expect(link.relList.contains('noreferrer')).toBe(true)
    expect(link.relList.contains('noopener')).toBe(true)
    await sends('device_code', { login_id: 'l1', code: 'AB-12' })
    expect(screen.getByRole<HTMLAnchorElement>('link').href).toBe(url)
    expect(field()).toBeNull()
    expect(open).not.toHaveBeenCalled()
    expect(say).not.toHaveBeenCalled()
  } finally {
    open.mockRestore()
    close()
  }
})

it('takes one line from start even if the program is silent and keeps typed input when its output disappears', async () => {
  const { say, sends, close } = begin()
  await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Sign in' })) })
  expect(field()).toBeNull()

  await sends('started', started)
  await write('first')
  expect(say.mock.calls).toEqual([text('first')])
  await sends('input_ready', {})
  // The pipe of the program is cut anywhere, not at the end of a line.
  await sends('output', { stream: 'stdout', text: 'Opening the browser\nPaste the co' })
  await sends('output', { stream: 'stdout', text: 'de here > ' })
  expect(screen.getByText(/Opening the browser/).textContent).toBe('Opening the browser\nPaste the code here > ')

  const input = screen.getByRole<HTMLInputElement>('textbox')
  fireEvent.input(input, { target: { value: 'made-up-code' } })
  await sends('output', { stream: 'stdout', text: ' '.repeat(8100) })
  expect(field()?.value).toBe('made-up-code')
  const form = input.form
  if (!form) throw new Error('there is no form')
  await act(async () => { fireEvent.submit(form) })
  await write('too-early')
  expect(say.mock.calls).toEqual([text('first'), text('made-up-code')])
  await sends('input_ready', {})
  await write('another-code')
  expect(say.mock.calls).toEqual([text('first'), text('made-up-code'), text('another-code')])

  await sends('device_code', { login_id: 'l1', code: 'WDJB-MJHT' })
  expect(field()).toBeNull()
  close()
})

it('keeps a line that was not sent in its field, and says nothing of the kind once the line has reached the program', async () => {
  const answers: ((answer: Awaited<ReturnType<FlowServer['say']>>) => void)[] = []
  const { say, sends, close } = begin()
  say.mockImplementation(() => new Promise((resolve) => { answers.push(resolve) }))
  await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Sign in' })) })
  await sends('started', started)
  await sends('output', { stream: 'stdout', text: 'Paste the code here > ' })

  await write('made-up-code')
  await act(async () => { answers[0]?.({ kind: 'not_sent', why: 'the server is busy' }) })
  const alertEl = screen.getByRole('alert')
  expect(alertEl.textContent).toContain('the server is busy')
  expect(field()?.value).toBe('made-up-code')
  expect(field()?.getAttribute('aria-invalid')).toBeNull()
  const describedBy = field()?.getAttribute('aria-describedby')
  expect(describedBy).toBeTruthy()
  expect(document.getElementById(describedBy!)).toBe(alertEl)
  // The answer was wrong, and it has arrived after all.
  await sends('input_ready', {})
  expect(field()?.value).toBe('')

  // The server can say that it has arrived before it answers the press, and that answer can be lost.
  await write('made-up-code')
  await sends('input_ready', {})
  expect(field()?.value).toBe('')
  await act(async () => { answers[1]?.({ kind: 'unconfirmed' }) })
  expect(screen.queryByRole('alert')).toBeNull()
  close()
})

it('sends the keys of a menu to the login one after the other, as they were pressed', async () => {
  const { say, sends, close } = begin()
  await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Sign in' })) })
  await sends('started', started)
  await sends('screen', { text: 'A made-up menu' })

  await press('ArrowDown')
  await press('ArrowDown')
  // Held down while the first is on its way: it is not a press of its own.
  await press('ArrowDown', { repeat: true })
  await press('Enter')
  expect(say.mock.calls).toEqual([key('down')])
  for (let arrived = 0; arrived < 3; arrived += 1) await sends('input_ready', {})
  expect(say.mock.calls).toEqual([key('down'), key('down'), key('enter')])
  close()
})

it('keeps an unconfirmed line, blocks another submission and resumes on delivery without erasing newer text', async () => {
  const { say, sends, close } = begin()
  say.mockResolvedValueOnce({ kind: 'unconfirmed' })
  await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Sign in' })) })
  await sends('started', started)
  await sends('output', { stream: 'stdout', text: 'Paste the code here > ' })
  await write('first')
  expect(field()?.value).toBe('first')
  expect(screen.queryByRole('alert')).not.toBeNull()
  await write('another')
  expect(say.mock.calls).toEqual([text('first')])
  await sends('input_ready', {})
  expect(screen.queryByRole('alert')).toBeNull()
  expect(field()?.value).toBe('another')
  await write('another')
  expect(say.mock.calls).toEqual([text('first'), text('another')])
  close()
})

it('lets go of the keys that wait once one was turned down', async () => {
  const answers: ((answer: Awaited<ReturnType<FlowServer['say']>>) => void)[] = []
  const { say, sends, close } = begin()
  say.mockImplementation(() => new Promise((resolve) => { answers.push(resolve) }))
  await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Sign in' })) })
  await sends('started', started)
  await sends('screen', { text: 'A made-up menu' })

  await press('ArrowDown')
  await press('ArrowDown')
  await press('Enter')
  await act(async () => { answers[0]?.({ kind: 'not_sent', why: 'The previous login input has not been consumed yet.' }) })
  await sends('input_ready', {})
  expect(say.mock.calls).toEqual([key('down')])
  close()
})
