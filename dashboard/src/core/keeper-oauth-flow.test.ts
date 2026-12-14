// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ObserverFrame } from './observer'
import {
  KEEPER_IDENTITY_TOPIC,
  disconnectKeeperOAuth,
  refreshKeeperIdentityTools,
  startKeeperOAuthPopupFlow,
  type ActiveKeeperOAuthFlow,
  type KeeperOAuthFlowHandle,
} from './keeper-oauth-flow'
import { resourceCache } from './resource-cache'
import { ok } from '../lib/result'

const frameListeners = new Set<(frame: ObserverFrame) => void>()
const reconnectListeners = new Set<() => void>()

vi.mock('./observer', async () => {
  const actual = await vi.importActual<typeof import('./observer')>('./observer')
  return {
    ...actual,
    subscribeObserverFrames: (listener: (frame: ObserverFrame) => void) => {
      frameListeners.add(listener)
      return () => { frameListeners.delete(listener) }
    },
    subscribeObserverReconnect: (listener: () => void) => {
      reconnectListeners.add(listener)
      return () => { reconnectListeners.delete(listener) }
    },
  }
})

type Answer = { ok: true, value: unknown } | { ok: false, error: { kind: string, status?: number, message: string } }

const transport = vi.hoisted(() => ({
  start: { authorize_url: 'https://auth.example.com/authorize?state=s', attempt_id: 'att-1', expires_in: 600 } as Record<string, unknown>,
  status: [] as Array<() => Promise<Answer>>,
  statusReads: 0,
  /** What each write sent, and the path of each status read. */
  writes: [] as Array<{ path: string, body: unknown }>,
  statusPaths: [] as string[],
  // When set, the start answers only once it resolves.
  startHeld: null as Promise<void> | null,
}))

vi.mock('./transport', async () => {
  const actual = await vi.importActual<typeof import('./transport')>('./transport')
  return {
    ...actual,
    apiMutate: async (_method: string, path: string, body: unknown) => {
      transport.writes.push({ path, body })
      if (transport.startHeld) await transport.startHeld
      return { ok: true, value: transport.start }
    },
    apiGet: async (path: string) => {
      if (!path.startsWith('/api/v1/keepers/oauth/attempt-status?')) throw new Error(`unexpected read ${path}`)
      transport.statusReads++
      transport.statusPaths.push(path)
      const next = transport.status.shift()
      if (!next) throw new Error('a status read nobody expected')
      return next()
    },
  }
})

const answer = (value: Record<string, unknown>) => () => Promise.resolve<Answer>({ ok: true, value })

function changed(keeper: string): ObserverFrame {
  const data = { type: 'workspace_dataset_changed', dataset: 'keeper_oauth_attempts', keeper, ts_unix: 1 }
  return { id: null, event: 'message', data, raw: JSON.stringify(data) }
}

const emit = (frame: ObserverFrame) => { for (const listener of frameListeners) listener(frame) }
const reconnect = () => { for (const listener of reconnectListeners) listener() }

let states: ActiveKeeperOAuthFlow[]
let settled: boolean | null
let handle: KeeperOAuthFlowHandle | null

function begin() {
  handle = startKeeperOAuthPopupFlow({
    keeper: 'sangsu',
    provider: 'slack',
    providerLabel: 'Slack',
    onUpdate: state => { states.push(state) },
    onSettled: ok => { settled = ok },
  })
}

async function start() {
  begin()
  await vi.advanceTimersByTimeAsync(0)
  expect(states.at(-1)).toMatchObject({ phase: 'awaiting_user', attemptId: 'att-1' })
}

beforeEach(() => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'setInterval', 'clearInterval', 'Date'] })
  const popup = { closed: false, close: vi.fn(), location: { href: '' } }
  vi.spyOn(window, 'open').mockReturnValue(popup as unknown as Window)
  transport.start = { authorize_url: 'https://auth.example.com/authorize?state=s', attempt_id: 'att-1', expires_in: 600 }
  transport.status = []
  transport.statusReads = 0
  transport.writes = []
  transport.statusPaths = []
  transport.startHeld = null
  states = []
  settled = null
  handle = null
})

afterEach(() => {
  handle?.cancel()
  frameListeners.clear()
  reconnectListeners.clear()
  vi.useRealTimers()
  vi.restoreAllMocks()
})

/** A read that says what a Keeper is attached to, as the roster's service marks are. */
const ATTACHMENT_READ = 'test:keeper-attachments'

function attachmentReadIsStale(): boolean {
  const read = resourceCache.peek<number>(ATTACHMENT_READ)
  return read?.kind === 'value' && read.stale
}

describe('Keeper OAuth accounts', () => {
  const accountOf = (path: string) => new URLSearchParams(path.split('?')[1]).get('account')

  it.each([
    ['work', { provider: 'slack', account: 'work' }, 'work'],
    ['default', { provider: 'slack' }, null],
    [undefined, { provider: 'slack' }, null],
  ] as const)('logs in as %s and reads that attempt as it', async (account, body, read) => {
    handle = startKeeperOAuthPopupFlow({
      keeper: 'sangsu',
      provider: 'slack',
      account,
      providerLabel: 'Slack',
      onUpdate: state => { states.push(state) },
      onSettled: ok => { settled = ok },
    })
    await vi.advanceTimersByTimeAsync(0)
    transport.status.push(answer({ kind: 'failed' }))
    emit(changed('sangsu'))
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.writes).toEqual([{ path: '/api/v1/keepers/sangsu/oauth-login', body }])
    expect(transport.statusPaths.map(accountOf)).toEqual([read])
  })

  it('detaches and refreshes the named account, and names none for default', async () => {
    await disconnectKeeperOAuth('sangsu', 'slack', 'work')
    await disconnectKeeperOAuth('sangsu', 'slack', 'default')
    await refreshKeeperIdentityTools('sangsu', 'slack', 'work')
    await refreshKeeperIdentityTools('sangsu', 'slack')
    expect(transport.writes).toEqual([
      { path: '/api/v1/keepers/oauth/disconnect', body: { keeper: 'sangsu', provider: 'slack', account: 'work' } },
      { path: '/api/v1/keepers/oauth/disconnect', body: { keeper: 'sangsu', provider: 'slack' } },
      { path: '/api/v1/keepers/sangsu/identity-refresh', body: { provider: 'slack', account: 'work' } },
      { path: '/api/v1/keepers/sangsu/identity-refresh', body: { provider: 'slack' } },
    ])
  })
})

describe('Keeper OAuth popup flow', () => {
  it('marks the reads of what a Keeper is attached to stale when the attach completes, not when it fails', async () => {
    resourceCache.clearAll()
    await resourceCache.fetch(ATTACHMENT_READ, async () => ok(1), { topics: [KEEPER_IDENTITY_TOPIC] })

    await start()
    transport.status.push(answer({ kind: 'failed' }))
    emit(changed('sangsu'))
    await vi.advanceTimersByTimeAsync(0)
    expect(settled).toBe(false)
    expect(attachmentReadIsStale()).toBe(false)

    states = []
    settled = null
    await start()
    transport.status.push(answer({ kind: 'completed', tool_discovery: { kind: 'discovered', count: 2 } }))
    emit(changed('sangsu'))
    await vi.advanceTimersByTimeAsync(0)
    expect(settled).toBe(true)
    expect(attachmentReadIsStale()).toBe(true)
  })

  it('marks those reads stale for an attach the server confirms after the flow was cancelled', async () => {
    resourceCache.clearAll()
    await resourceCache.fetch(ATTACHMENT_READ, async () => ok(1), { topics: [KEEPER_IDENTITY_TOPIC] })

    // The start is out when the tab is left, and the server answers that it attached at once.
    let release: () => void = () => {}
    transport.startHeld = new Promise<void>((resolve) => { release = resolve })
    transport.start = { attached: true, message: 'attached' }
    begin()
    handle?.cancel()
    release()
    await vi.advanceTimersByTimeAsync(0)

    expect(settled).toBeNull()
    expect(attachmentReadIsStale()).toBe(true)
  })

  it('reads the attempt when the server announces a change for its Keeper, not on a timer', async () => {
    await start()
    await vi.advanceTimersByTimeAsync(60_000)
    expect(transport.statusReads).toBe(0)

    emit(changed('another-keeper'))
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.statusReads).toBe(0)

    transport.status.push(answer({ kind: 'completed', tool_discovery: { kind: 'discovered', count: 2 } }))
    emit(changed('sangsu'))
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.statusReads).toBe(1)
    expect(settled).toBe(true)
    expect(states.at(-1)?.message).toBe('Slack 연결 완료 (도구 2개 발견).')
    expect(frameListeners.size).toBe(0)
  })

  it('reads once when the consent window the server gave has passed', async () => {
    transport.start = { ...transport.start, expires_in: 90 }
    await start()
    await vi.advanceTimersByTimeAsync(89_999)
    expect(transport.statusReads).toBe(0)

    transport.status.push(answer({ kind: 'expired' }))
    await vi.advanceTimersByTimeAsync(1)
    expect(transport.statusReads).toBe(1)
    expect(settled).toBe(false)
    expect(states.at(-1)?.message).toBe('Slack OAuth 인증 시간이 초과되었습니다. 다시 시도하세요.')
  })

  it('waits out the seconds the latest awaiting answer gives', async () => {
    transport.start = { ...transport.start, expires_in: 90 }
    await start()
    transport.status.push(answer({ kind: 'awaiting_consent', expires_in: 120 }))
    emit(changed('sangsu'))
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.statusReads).toBe(1)

    // The start's deadline at 90 s gave way to the answer's at 120 s.
    await vi.advanceTimersByTimeAsync(119_999)
    expect(transport.statusReads).toBe(1)

    transport.status.push(answer({ kind: 'expired' }))
    await vi.advanceTimersByTimeAsync(1)
    expect(transport.statusReads).toBe(2)
    expect(settled).toBe(false)
  })

  it('keeps the deadline when an awaiting answer gives no seconds', async () => {
    transport.start = { ...transport.start, expires_in: 90 }
    await start()
    transport.status.push(answer({ kind: 'awaiting_consent' }))
    emit(changed('sangsu'))
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.statusReads).toBe(1)

    transport.status.push(answer({ kind: 'expired' }))
    await vi.advanceTimersByTimeAsync(90_000)
    expect(transport.statusReads).toBe(2)
    expect(settled).toBe(false)
  })

  it('reads a change announced before the start answered once the attempt is known', async () => {
    let answerStart: (() => void) | null = null
    transport.startHeld = new Promise<void>(resolve => { answerStart = resolve })
    begin()
    await vi.advanceTimersByTimeAsync(0)
    // Another tab takes over this Keeper's login before this start answers.
    emit(changed('sangsu'))
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.statusReads).toBe(0)

    transport.status.push(answer({ kind: 'superseded' }))
    answerStart!()
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.statusReads).toBe(1)
    expect(settled).toBe(false)
    expect(states.at(-1)?.message).toBe('Slack OAuth 실패 (superseded).')
  })

  it('reads the attempt after the observer reconnects', async () => {
    await start()
    transport.status.push(answer({ kind: 'failed' }))
    reconnect()
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.statusReads).toBe(1)
    expect(settled).toBe(false)
    expect(states.at(-1)?.message).toBe('Slack OAuth 실패 (failed).')
  })

  it('reads a change that arrives during a read after that read', async () => {
    await start()
    let admit: (() => void) | null = null
    transport.status.push(() => new Promise<Answer>(resolve => {
      admit = () => resolve({ ok: true, value: { kind: 'callback_admitted' } })
    }))
    transport.status.push(answer({ kind: 'completed', tool_discovery: { kind: 'discovered', count: 1 } }))
    emit(changed('sangsu'))
    await vi.advanceTimersByTimeAsync(0)
    emit(changed('sangsu'))
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.statusReads).toBe(1)

    admit!()
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.statusReads).toBe(2)
    expect(states.some(state => state.phase === 'completing')).toBe(true)
    expect(settled).toBe(true)
  })

  it('reads again after a failed read, and gives up after five in a row', async () => {
    await start()
    const unavailable = () => Promise.resolve<Answer>({ ok: false, error: { kind: 'server', status: 503, message: 'down' } })
    transport.status.push(unavailable, unavailable, unavailable, unavailable, unavailable)
    emit(changed('sangsu'))
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.statusReads).toBe(1)
    await vi.advanceTimersByTimeAsync(1_500 * 4)
    expect(transport.statusReads).toBe(5)
    expect(settled).toBe(false)
    expect(states.at(-1)?.message).toBe('Slack OAuth 상태 확인 실패: down')
    await vi.advanceTimersByTimeAsync(60_000)
    expect(transport.statusReads).toBe(5)
  })
})
