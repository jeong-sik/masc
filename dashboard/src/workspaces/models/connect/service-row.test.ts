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
  service: 'claude-code', label: 'Claude Code', billing: 'SUBSCRIPTION', way: { kind: 'login' }, installed: true, page: 'https://example.test/install',
  connected: 1, takesAnother: true, suggested: null, offers: [],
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
    connect: vi.fn(), replaceKey: vi.fn(), say: vi.fn(), check: vi.fn(), signIn: vi.fn(),
  }, async () => ok<Connections>({ found: [], services: [computer.has], ownServer: null }), ROW, 'home')
  await session.lookAgain()
  const Scene = ({ opened }: { readonly opened: ConnectSession }) => html`
    <${ModelsContext.Provider} value=${makeView(settings.held.value)}>
      <${Headline} />
      <ul>${opened.look.value.connections?.services.map((service) => html`<${ServiceRow} key=${service.service} session=${opened} service=${service} />`)}</ul>
    <//>
  `
  render(html`<${Scene} opened=${session} />`)
  return { settings, computer }
}
const headline = () => document.querySelector('.mdl-headline')?.textContent
const signInAgain = () => screen.queryByRole('button', { name: '다시 로그인' })

it('takes the word of a missing program off the screen behind it, once that is installed and looked for again', async () => {
  const { settings, computer } = await open({ installed: false })
  expect(headline()).toContain('Claude Code가 이 컴퓨터에 없습니다')
  computer.has = claude
  settings.now = withAccount({ state: 'UNVERIFIED', cause: null, until: null })
  await act(async () => { fireEvent.click(screen.getByRole('button', { name: '다시 찾기' })) })
  expect(headline()).not.toContain('Claude Code가 이 컴퓨터에 없습니다')
  expect(signInAgain()).not.toBeNull()
})

it.each([true, false])('has nobody sign in to a command that points nowhere, whether or not it takes another account: %s', async (takesAnother) => {
  await open({ takesAnother })
  expect(screen.getByText(/^설정 파일의 command가 가리키는 자리에 Claude Code가 없습니다\./)).toBeTruthy()
  expect(signInAgain()).toBeNull()
})
