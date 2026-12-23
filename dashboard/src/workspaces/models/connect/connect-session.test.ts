import { expect, it, vi } from 'vitest'
import { ok } from '../../../lib/result'
import { fakeLineServer } from '../../../test-support/model-line'
import { makeSettings } from '../../../test-support/model-settings'
import { createSaveLine } from '../save-line'
import type { FlowServer } from './connect-flow'
import { foundRow, inPlace, openConnectSession } from './connect-session'
import type { Found } from './connections-read'
import type { signIn } from './sign-in'

const found = (service: string, login: string | null = null): Found => ({ service, label: service, way: { kind: 'own_login' }, login, sameLoginAs: [] })

it('keeps what was found in its place, with what was connected here, and puts what is new last', () => {
  const [codex, claude, glm] = [found('codex'), found('claude-code'), found('glm')]
  const again = found('claude-code', 'ada@example.test')

  expect(inPlace([codex, claude, glm], [found('kimi'), again], (row) => row === foundRow(codex))).toEqual([codex, again, found('kimi')])
})

it('ends the login of a row when another one is unfolded, and does not connect what it had begun', async () => {
  const connect = vi.fn()
  const seen: AbortSignal[] = []
  const running: typeof signIn = (_who, { signal }) => new Promise((resolve) => {
    seen.push(signal)
    signal.addEventListener('abort', () => resolve({ kind: 'stopped' }))
  })
  const settings = fakeLineServer(makeSettings())
  const server: FlowServer = {
    stored: settings.stored,
    save: settings.save,
    line: createSaveLine(settings),
    connect,
    replaceKey: vi.fn(),
    say: vi.fn(),
    check: vi.fn(),
    signIn: running,
  }
  const session = openConnectSession(server, async () => ok({ found: [], services: [], ownServer: null }))
  session.unfold('service/codex')
  const login = session.flow.signIn('service/codex', 'codex', { plan: { kind: 'left_out' }, first: null })
  session.unfold('service/claude-code')
  await login

  expect(seen.map((signal) => signal.aborted)).toEqual([true])
  expect(session.flow.rows.value.get('service/codex')?.phase).toEqual({ kind: 'idle' })
  expect(connect).not.toHaveBeenCalled()
})
