import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { html } from '../../../lib/html'
import { ok } from '../../../lib/result'
import { fakeLineServer } from '../../../test-support/model-line'
import { makeAccount, makeService, makeSettings, makeView } from '../../../test-support/model-settings'
import { Headline } from '../headline'
import type { ModelAccount } from '../model-types'
import { ModelsContext } from '../models-view'
import { createSaveLine } from '../save-line'
import { openConnectSession, serviceRow, type ConnectSession } from './connect-session'
import type { ConnectableService, Connections } from './connections-read'
import { ServiceRow } from './service-row'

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

/** The headline, and over it the row of the service, unfolded for its account. */
async function open(over: Partial<ConnectableService>) {
  const settings = fakeLineServer(withAccount(MISSING))
  const computer = { has: { ...claude, ...over } }
  const session = openConnectSession({
    stored: settings.stored, reread: settings.reread, save: settings.save, line: createSaveLine(settings),
    connect: async () => ({ kind: 'refused', refusals: [{ code: 'key_refused' }] }), replaceKey: vi.fn(), say: vi.fn(), check: vi.fn(), signIn: vi.fn(),
  }, async () => ok<Connections>({ found: [], services: [computer.has], ownServer: null }), ROW, 'home')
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
