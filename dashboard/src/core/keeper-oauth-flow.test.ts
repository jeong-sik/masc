// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ObserverFrame } from './observer'
import {
  KEEPER_IDENTITY_TOPIC,
  disconnectKeeperOAuth,
  refreshKeeperIdentityTools,
  setKeeperIdentitySwitch,
  startKeeperOAuthPopupFlow,
  type ActiveKeeperOAuthFlow,
  type KeeperOAuthFlowHandle,
} from './keeper-oauth-flow'
import { resourceCache } from './resource-cache'
import { detachment } from './keeper-disconnect.test-fixture'
import { parseHttpsUrl, stripAnsi } from './setup-login-stream'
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

const REFUSAL_PATH = vi.hoisted(() => '/api/v1/keepers/oauth/client-document-refused')

const transport = vi.hoisted(() => ({
  start: { authorize_url: 'https://auth.example.com/authorize?state=s', attempt_id: 'att-1', expires_in: 600 } as Record<string, unknown>,
  status: [] as Array<() => Promise<Answer>>,
  statusReads: 0,
  /** What each write sent, and the path of each status read. */
  writes: [] as Array<{ path: string, body: unknown }>,
  statusPaths: [] as string[],
  // When set, the start answers only once it resolves.
  startHeld: null as Promise<void> | null,
  /** The answer to the operator's report that the service refused the client document. */
  refusal: { ok: true, value: { recorded: true } } as Answer,
}))

vi.mock('./transport', async () => {
  const actual = await vi.importActual<typeof import('./transport')>('./transport')
  return {
    ...actual,
    apiMutate: async (_method: string, path: string, body: unknown) => {
      transport.writes.push({ path, body })
      if (path === REFUSAL_PATH) return transport.refusal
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
  transport.refusal = { ok: true, value: { recorded: true } }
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

  it('accepts a switch only for this Keeper, provider and exact requested state', async () => {
    const saved = { ok: true, keeper: 'sangsu', provider: 'slack', enabled: false }
    transport.start = saved
    expect((await setKeeperIdentitySwitch('sangsu', 'slack', false)).ok).toBe(true)
    for (const result of [
      {}, { ok: true }, { ...saved, ok: false }, { ...saved, keeper: 'other' },
      { ...saved, provider: 'github' }, { ...saved, enabled: true }, { ...saved, enabled: 'false' },
      { ...saved, error: 'failed' }, { ...saved, switch_problem: 'stale' },
    ]) {
      transport.start = result
      expect(await setKeeperIdentitySwitch('sangsu', 'slack', false))
        .toMatchObject({ ok: false, error: { kind: 'decode', retryable: false } })
    }
  })

  it('checks the account and the discovered tools, including an empty catalog', async () => {
    const catalog = {
      keeper: 'sangsu', provider: 'slack', provider_label: 'Slack', account: 'default',
      discovered_at: 1.5, tools: [],
    }
    transport.start = catalog
    expect((await refreshKeeperIdentityTools('sangsu', 'slack')).ok).toBe(true)
    expect((await refreshKeeperIdentityTools('sangsu', 'slack', 'work')).ok).toBe(false)
    transport.start = { ...catalog, account: 'work', tools: ['search'] }
    expect((await refreshKeeperIdentityTools('sangsu', 'slack', 'work')).ok).toBe(true)
    for (const result of [
      {}, { ok: true }, { ...catalog, keeper: 'other' }, { ...catalog, provider: 'github' },
      { ...catalog, discovered_at: -1 }, { ...catalog, tools: undefined },
      { ...catalog, tools: ['search', null] }, { ...catalog, tools: ['  '] }, { ...catalog, error: 'stale' },
    ]) {
      transport.start = result
      expect((await refreshKeeperIdentityTools('sangsu', 'slack')).ok).toBe(false)
    }
  })

  it('requires a complete local detachment for the account that was requested', async () => {
    const done = detachment('sangsu', 'slack', 'work')
    const remove = () => disconnectKeeperOAuth('sangsu', 'slack', 'work')
    for (const invalid of [
      {}, { ok: true }, { ...done, error: 'failed' }, { ...done, provider: 'github' },
      { ...done, keeper: 'other' }, { ...done, account: 'default' },
      { ...done, at: -1 }, { ...done, cleared_env: [] }, { ...done, login_kept_here: null },
      { ...done, deleted: { use_of_shared_login: false } },
      { ...done, deleted: { ...done.deleted, refresh_token: 'yes' } },
    ]) {
      transport.start = invalid
      expect(await remove()).toMatchObject({ ok: false, error: { kind: 'decode', retryable: false } })
    }
    transport.start = {
      ...done, receipt_status: 'unconfirmed', registration_reset: 'unconfirmed',
      deleted: { ...done.deleted, use_of_shared_login: true, refresh_token: false },
    }
    expect(await remove()).toEqual({ ok: true, value: {
      receiptRecorded: false, registrationReset: false, leftSharedLogin: true,
      revocation: { kind: 'not_asked' },
    } })
    transport.start = { ...done, revocation: { kind: 'revoked', error: 'refused' } }
    expect(await remove()).toMatchObject({ ok: true, value: { revocation: { kind: 'unread' } } })
  })

  it('detaches and refreshes the named account, and names none for default', async () => {
    transport.start = detachment('sangsu', 'slack', 'work')
    expect((await disconnectKeeperOAuth('sangsu', 'slack', 'work')).ok).toBe(true)
    transport.start = detachment('sangsu', 'slack')
    expect((await disconnectKeeperOAuth('sangsu', 'slack', 'default')).ok).toBe(true)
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

  it('says who else uses the login, and who was to and does not: the window that said so is closed', async () => {
    await start()
    transport.status.push(answer({
      kind: 'completed',
      tool_discovery: { kind: 'discovered', count: 2 },
      shared: { keepers: ['sangsu', 'beta'], not_added: ['gamma'], without_tools: [], stopped: 'disk full' },
    }))
    emit(changed('sangsu'))
    await vi.advanceTimersByTimeAsync(0)
    expect(settled).toBe(true)
    for (const told of ['beta', 'gamma', 'disk full']) expect(states.at(-1)?.message).toContain(told)
  })

  it('says that a login is stored when only the Keeper that asked for it was left out', async () => {
    resourceCache.clearAll()
    await resourceCache.fetch(ATTACHMENT_READ, async () => ok(1), { topics: [KEEPER_IDENTITY_TOPIC] })
    await start()
    transport.status.push(answer({
      kind: 'failed',
      shared: { keepers: ['beta'], not_added: ['sangsu'], without_tools: [], stopped: 'disk full' },
    }))
    emit(changed('sangsu'))
    await vi.advanceTimersByTimeAsync(0)
    expect(settled).toBe(false)
    for (const told of ['sangsu', 'beta', 'disk full']) expect(states.at(-1)?.message).toContain(told)
    // beta's login did change.
    expect(attachmentReadIsStale()).toBe(true)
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

describe('A service that cannot read masc\'s client document', () => {
  const LOGIN_PATH = '/api/v1/keepers/sangsu/oauth-login'
  const consent = (attemptId: string, client: Record<string, unknown>) => ({
    authorize_url: `https://auth.example.com/authorize?state=${attemptId}`,
    attempt_id: attemptId,
    expires_in: 600,
    ...client,
  })

  function registerInsteadOf(state: ActiveKeeperOAuthFlow | undefined): () => KeeperOAuthFlowHandle {
    const registerInstead = state?.registerInstead
    if (!registerInstead) throw new Error('the waiting login offers no registration')
    return registerInstead
  }

  it('offers registering instead only for a login that names the document', async () => {
    transport.start = consent('att-1', { client: 'registered', registration_client_name: 'MASC' })
    await start()
    expect(states.at(-1)?.registerInstead).toBeNull()
    handle?.cancel()
    transport.start = consent('att-1', { client: 'operator_app' })
    await start()
    expect(states.at(-1)?.registerInstead).toBeNull()
    handle?.cancel()
    transport.start = consent('att-1', { client: 'document' })
    await start()
    expect(states.at(-1)?.registerInstead).toBeTypeOf('function')
  })

  it('records the refusal for the waiting attempt, then starts a login that registers', async () => {
    transport.start = consent('att-1', { client: 'document' })
    await start()
    const registerInstead = registerInsteadOf(states.at(-1))
    transport.start = consent('att-2', { client: 'registered', registration_client_name: 'MASC' })
    handle = registerInstead()
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.writes).toEqual([
      { path: LOGIN_PATH, body: { provider: 'slack' } },
      { path: REFUSAL_PATH, body: { keeper: 'sangsu', provider: 'slack', attempt_id: 'att-1' } },
      { path: LOGIN_PATH, body: { provider: 'slack' } },
    ])
    expect(states.at(-1)).toMatchObject({ phase: 'awaiting_user', attemptId: 'att-2', registerInstead: null })
    expect(settled).toBeNull()
  })

  it('opens the next login window inside the click and closes the waiting one', async () => {
    transport.start = consent('att-1', { client: 'document' })
    await start()
    const registerInstead = registerInsteadOf(states.at(-1))
    const opened = vi.mocked(window.open)
    const waitingWindow = opened.mock.results[0]?.value
    handle = registerInstead()
    expect(opened).toHaveBeenCalledTimes(2)
    expect(waitingWindow?.close).toHaveBeenCalledTimes(1)
  })

  it('names the account of the waiting login in the report', async () => {
    transport.start = consent('att-1', { client: 'document' })
    handle = startKeeperOAuthPopupFlow({
      keeper: 'sangsu',
      provider: 'slack',
      account: 'work',
      providerLabel: 'Slack',
      onUpdate: state => { states.push(state) },
      onSettled: ok => { settled = ok },
    })
    await vi.advanceTimersByTimeAsync(0)
    handle = registerInsteadOf(states.at(-1))()
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.writes[1]).toEqual({
      path: REFUSAL_PATH,
      body: { keeper: 'sangsu', provider: 'slack', attempt_id: 'att-1', account: 'work' },
    })
  })

  it('starts no login when the refusal was not recorded', async () => {
    transport.start = consent('att-1', { client: 'document' })
    await start()
    transport.refusal = { ok: false, error: { kind: 'http', status: 409, message: 'no login with this attempt is waiting' } }
    handle = registerInsteadOf(states.at(-1))()
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.writes.map(write => write.path)).toEqual([LOGIN_PATH, REFUSAL_PATH])
    expect(states.at(-1)).toMatchObject({ phase: 'failed', registerInstead: null })
    expect(settled).toBe(false)
  })

  it('strips colon-SGR, OSC-8 hyperlinks, and 2-byte Fe/Fp ESC around OAuth URLs via setup-login-stream', () => {
    const decorated = '\x1b=\x1bM\x1b[38:2:0:200:100m\x1b]8;;https://auth.example.com/device?code=AB-12\x07https://auth.example.com/device?code=AB-12\x1b]8;;\x07\x1b[0m\x1b>'
    const cleaned = stripAnsi(decorated)
    expect(cleaned).toBe('https://auth.example.com/device?code=AB-12')
    expect(parseHttpsUrl(`  ${cleaned}  `)).toBe('https://auth.example.com/device?code=AB-12')
    expect(parseHttpsUrl('http://auth.example.com/device')).toBeNull()
    expect(parseHttpsUrl('not a url')).toBeNull()
  })
})
