import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { html } from '../../../lib/html'
import { ok } from '../../../lib/result'
import { fakeLineServer } from '../../../test-support/model-line'
import { makeAccount, makeOffer, makeService, makeSettings, makeView } from '../../../test-support/model-settings'
import { Headline } from '../headline'
import type { ModelAccount } from '../model-types'
import { ModelsContext } from '../models-view'
import { createSaveLine } from '../save-line'
import { createConnectFlow, type FlowServer } from './connect-flow'
import { RowResult } from './row-result'
import { openConnectSession, OWN_SERVER_ROW, serviceRow, type ConnectSession } from './connect-session'
import type { ConnectableService, Connections } from './connections-read'
import { OwnServerRow, ServiceRow } from './service-row'

beforeEach(() => { Element.prototype.scrollIntoView = vi.fn() })
afterEach(cleanup)

const claude: ConnectableService = {
  service: 'claude-code', label: 'Claude Code', billing: 'SUBSCRIPTION', way: { kind: 'login' }, installed: true, misdirectedAccounts: [],
  page: 'https://example.test/install', connected: 1, takesAnother: true, suggested: null, offers: [],
}
const ROW = serviceRow(claude)
const MISSING: ModelAccount['standing'] = { state: 'BLOCKED_ACCOUNT', cause: 'PROGRAM_MISSING', until: null }
const withAccount = (standing: ModelAccount['standing']) =>
  makeSettings({ services: [makeService('claude-code', [makeAccount('home', 0, { standing })], { label: 'Claude Code' })] })

const REFUSED = { kind: 'refused', refusals: [{ code: 'key_refused' }] } as const

const flowServer = (settings: ReturnType<typeof fakeLineServer>, connect: FlowServer['connect']): FlowServer => ({
  stored: settings.stored, reread: settings.reread, save: settings.save, line: createSaveLine(settings),
  connect, replaceKey: vi.fn(), say: vi.fn(), check: vi.fn(), signIn: vi.fn(),
})

it('requires a new check when a different login takes the same account name', async () => {
  const shown = (scopeId: string) => makeSettings({
    services: [makeService('claude-code', [makeAccount('home', 0, { scopeId })], { offers: [makeOffer('opus')] })],
  })
  const settings = fakeLineServer(shown('selected'))
  const checked: string[] = []
  const flow = createConnectFlow({
    ...flowServer(settings, async () => REFUSED),
    signIn: async () => ({ kind: 'done', id: 'login' }),
    check: async (_, { onAnswer }) => {
      checked.push(settings.held.peek().services[0]?.accounts[0]?.scopeId ?? '')
      onAnswer({ at: 0, answer: { kind: 'answered', account: 'home', seconds: 2, model: null } })
      return { kind: 'over' }
    },
  }, { onChanged: vi.fn(), onFailed: vi.fn(), onMissed: vi.fn() })
  await flow.signInAgain(ROW, 'home', settings.held.peek())
  function Scene() {
    const state = flow.rows.value.get(ROW)
    if (!state?.account) throw new Error('the login must return to its account')
    return html`<${ModelsContext.Provider} value=${makeView(settings.held.value)}>
      <${RowResult} flow=${flow} row=${ROW} state=${state} account=${state.account} label="Home" connectable=${claude} />
    <//>`
  }
  render(html`<${Scene} />`)
  const again = () => screen.queryByRole('button', { name: '다시 테스트' })
  expect(again()).toBeNull()
  await act(async () => { settings.held.value = shown('replacement') })
  expect(checked).toEqual(['selected'])
  await act(async () => { fireEvent.click(screen.getByRole('button', { name: '다시 테스트' })) })
  expect(checked).toEqual(['selected', 'replacement'])
  expect(again()).toBeNull()
  flow.close()
})

/** The headline, and over it the row of the service, unfolded for its account. */
async function open(over: Partial<ConnectableService>) {
  const settings = fakeLineServer(withAccount(MISSING))
  const computer = { has: { ...claude, ...over } }
  const session = openConnectSession(
    flowServer(settings, async () => REFUSED), async () => ok<Connections>({ found: [], services: [computer.has], ownServer: null }), ROW, 'home',
  )
  await session.lookAgain()
  const Scene = ({ opened }: { readonly opened: ConnectSession }) => html`
    <${ModelsContext.Provider} value=${makeView(settings.held.value)}>
      <${Headline} />
      <ul>${opened.look.value.connections?.services.map((service) => html`<${ServiceRow} key=${service.service} session=${opened} service=${service} />`)}</ul>
    <//>
  `
  render(html`<${Scene} opened=${session} />`)
  return { settings, computer, session }
}
const headline = () => document.querySelector('.mdl-headline')?.textContent
const signInAgain = () => screen.queryByRole('button', { name: '다시 로그인' })
const aboutCommand = () => screen.queryByTestId('connect-misdirected')
const lookAgain = () => act(async () => { fireEvent.click(screen.getByRole('button', { name: '다시 찾기' })) })

it('takes the word of a missing program off the screen behind it, once that is installed and looked for again', async () => {
  const { settings, computer } = await open({ installed: false })
  expect(headline()).toContain('이 컴퓨터에 Claude Code 프로그램이 없습니다')
  computer.has = claude
  settings.now = withAccount({ state: 'UNVERIFIED', cause: null, until: null })
  await lookAgain()
  expect(headline()).not.toContain('이 컴퓨터에 Claude Code 프로그램이 없습니다')
  expect(signInAgain()).not.toBeNull()
})

it('blames no command for a program that was installed while the window was open, though the settings are from before that', async () => {
  const { computer, session } = await open({ installed: false })
  computer.has = claude
  await act(() => session.flow.connect('service/glm', { connecting: { service: 'glm', with: { key: 'wrong' } }, plan: { kind: 'left_out' }, first: null }))
  expect(screen.queryByRole('button', { name: '다시 찾기' })).toBeNull()
  expect(aboutCommand()).toBeNull()
})

it.each([true, false])('has nobody sign in to a command that points nowhere, whether or not it takes another account: %s', async (takesAnother) => {
  const { settings, computer } = await open({ takesAnother, misdirectedAccounts: ['home'] })
  expect(aboutCommand()).not.toBeNull()
  expect(signInAgain()).toBeNull()
  computer.has = { ...claude, takesAnother }
  settings.isAway = true
  await lookAgain()
  expect(aboutCommand()).toBeNull()
  expect(signInAgain()).not.toBeNull()
})

const glm: ConnectableService = { ...claude, service: 'glm', label: 'GLM', way: { kind: 'key' }, connected: 0 }
const own = { label: 'Own server', connected: 0 }

it.each([
  { what: 'a service', row: serviceRow(glm), Row: ServiceRow, address: null },
  { what: 'a server at a wrong address', row: OWN_SERVER_ROW, Row: OwnServerRow, address: 'http://127.0.0.1:1/v1' },
])('gives the key back to its field once $what was not connected, and not while that is asked', async ({ row, Row, address }) => {
  const settings = fakeLineServer(makeSettings())
  let answer = () => {}
  const connect = vi.fn<FlowServer['connect']>(() => new Promise((resolve) => { answer = () => resolve(REFUSED) }))
  const session = openConnectSession(flowServer(settings, connect), async () => ok<Connections>({ found: [], services: [glm], ownServer: own }), row)
  render(html`<${ModelsContext.Provider} value=${makeView(settings.held.value)}>
    <ul><${Row} session=${session} service=${glm} server=${own} /></ul>
  <//>`)
  if (address !== null) fireEvent.change(screen.getByLabelText('주소'), { target: { value: address } })
  const field = screen.getByLabelText<HTMLInputElement>('키')
  field.value = 'sk-made-up-0123456789'
  fireEvent.click(screen.getByRole('button', { name: '연결' }))
  await waitFor(() => expect(connect).toHaveBeenCalledOnce())
  expect(field.value).toBe('')

  await act(async () => { answer() })
  await waitFor(() => expect(field.value).toBe('sk-made-up-0123456789'))
})
