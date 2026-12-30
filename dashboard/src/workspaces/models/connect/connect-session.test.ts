import { afterEach, expect, it, vi } from 'vitest'
import { bumpSessionEpoch, resetAuthStateForTests } from '../../../core/auth'
import { ok } from '../../../lib/result'
import { fakeLineServer } from '../../../test-support/model-line'
import { makeAccount, makeService, makeSettings } from '../../../test-support/model-settings'
import { createSaveLine } from '../save-line'
import type { FlowServer } from './connect-flow'
import { foundRow, inPlace, openConnectSession } from './connect-session'
import type { Connections, Found } from './connections-read'
import type { signIn } from './sign-in'

const found = (service: string, login: string | null = null): Found => ({ service, label: service, way: { kind: 'own_login', variable: null }, login, sameLoginAs: [] })

it('keeps what was found in its place, with what was connected here, and puts what is new last', () => {
  const [codex, claude, glm] = [found('codex'), found('claude-code'), found('glm')]
  const again = found('claude-code', 'ada@example.test')

  expect(inPlace([codex, claude, glm], [found('kimi'), again], (row) => row === foundRow(codex))).toEqual([codex, again, found('kimi')])
})

/** The parts of a server that a test does not come to are never answered. */
function serverWith(over: Partial<FlowServer>, settings = fakeLineServer(makeSettings())): FlowServer {
  return {
    stored: settings.stored,
    reread: settings.reread,
    save: settings.save,
    line: createSaveLine(settings),
    connect: vi.fn(),
    replaceKey: vi.fn(),
    say: vi.fn(),
    check: vi.fn(),
    signIn: vi.fn(),
    ...over,
  }
}
const PLAIN = { plan: { kind: 'left_out' }, first: null } as const

it('does not go on from a login that was done once it is connected from the list', async () => {
  const kept: Found = { ...found('codex'), way: { kind: 'kept_login', id: 'k1' } }
  const settings = fakeLineServer(makeSettings())
  const session = openConnectSession(serverWith({
    connect: vi.fn<FlowServer['connect']>()
      .mockResolvedValueOnce({ kind: 'failed', message: 'busy' })
      .mockImplementation(async () => {
        settings.now = makeSettings({ revision: 'r2', services: [makeService('codex', [makeAccount('codex-1', 0)])] })
        return { kind: 'done', value: {
          kind: 'saved', account: 'codex-1', revision: 'r2', orders: [], seats: [], jobs: [], warnings: [],
        } }
      }),
    check: async () => ({ kind: 'not_asked', message: 'no model yet' }),
    signIn: async () => ({ kind: 'done', id: 'l1' }),
  }, settings), async () => ok({ found: [kept], services: [], ownServer: null }))
  const login = () => session.flow.rows.value.get('service/codex')?.finishedLogin
  await session.flow.signIn('service/codex', 'codex', PLAIN)
  await vi.waitFor(() => { expect(session.look.value.connections?.found).toEqual([kept]) })
  expect(login()).toBe('l1')
  await session.flow.connect(foundRow(kept), { ...PLAIN, connecting: { service: 'codex', with: { kept_login: 'k1' } } })
  expect(login()).toBeNull()
})

it('shows what there is to connect while the settings are still being read', async () => {
  const session = openConnectSession(serverWith({ reread: () => new Promise(() => {}) }), async () => ok({ found: [found('codex')], services: [], ownServer: null }))
  await session.lookAgain()
  expect(session.look.value).toMatchObject({ isLooking: false, connections: { found: [found('codex')] } })
})

it('ends the login of a row when another one is unfolded, and does not connect what it had begun', async () => {
  const connect = vi.fn()
  const seen: AbortSignal[] = []
  const running: typeof signIn = (_who, { signal }) => new Promise((resolve) => {
    seen.push(signal)
    signal.addEventListener('abort', () => resolve({ kind: 'stopped' }))
  })
  const session = openConnectSession(serverWith({ connect, signIn: running }), async () => ok({ found: [], services: [], ownServer: null }))
  session.unfold('service/codex')
  const login = session.flow.signIn('service/codex', 'codex', PLAIN)
  session.unfold('service/claude-code')
  await login

  expect(seen.map((signal) => signal.aborted)).toEqual([true])
  expect(session.flow.rows.value.get('service/codex')?.phase).toEqual({ kind: 'idle' })
  expect(connect).not.toHaveBeenCalled()
})

afterEach(() => {
  resetAuthStateForTests()
})

it('blocks lookAgain and drops in-flight find replies after sessionEpoch advances without close', async () => {
  const reread = vi.fn(async () => null)
  let resolveFetch: ((value: ReturnType<typeof ok<Connections>>) => void) | null = null
  const fetch = vi.fn(() => new Promise<ReturnType<typeof ok<Connections>>>((resolve) => {
    resolveFetch = resolve
  }))
  const session = openConnectSession(serverWith({ reread }), fetch)

  // Case 1: In-flight find reply arriving after sessionEpoch advances is dropped.
  const inflight = session.lookAgain()
  expect(reread).toHaveBeenCalledTimes(1)
  expect(fetch).toHaveBeenCalledTimes(1)
  bumpSessionEpoch()
  resolveFetch!(ok({ found: [found('codex')], services: [], ownServer: null }))
  await inflight
  expect(session.look.value.connections).toBeNull()

  // Case 2: Calling lookAgain after sessionEpoch advanced calls neither server.reread nor fetch.
  await session.lookAgain()
  expect(reread).toHaveBeenCalledTimes(1)
  expect(fetch).toHaveBeenCalledTimes(1)
})
