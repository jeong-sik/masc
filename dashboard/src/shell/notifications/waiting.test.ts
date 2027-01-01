// @vitest-environment happy-dom
import { batch } from '@preact/signals-react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  hitlSourceStatus,
  pendingApprovals,
  pendingAsks,
  pendingGateApprovals,
  resetShellStateForTests,
  type HitlSourceKey,
  type HitlSourceState,
  type PendingApprovalItem,
  type PendingAskItem,
  type PendingGateItem,
} from '../shell-state'
import { activeWorkspaceId, authSession, resetAuthStateForTests, workspaceTargets } from '../../core/auth'
import { inboxItemPath } from '../../routes/paths'
import { initUserPrefs, updateUserPrefs, userPrefs } from '../../lib/user-prefs'
import { LANE_ADDON_ASKS_KEY, readLaneAddonAsks } from '../../workspaces/runtime/addon-asks-read'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { gqlAwaitingGoal, readAwaitingGoals } from '../../test-support/awaiting-goals'
import { browserLocks } from '../../test-support/browser-locks'
import { makePendingAsk } from '../../test-support/pending-ask'
import type { ShellNotification } from './model'
import { leadWaitNotices } from './notice-lead'
import { listenForWorkerOpens, pushPermission, setPushOpener } from './push'
import { clickPlan } from '../../sw/push-notice'
import { readWaitNoticeData, waitNoticeTag } from './wait-notice'
import { shellNotifications } from './store'
import { watchWaitingNotifications, type WaitingNotifications } from './waiting'

const WORKSPACE = 'ws-1'
const ASKED_AT = 1_797_000_000

function waitId(askId: string) {
  return 'ask:waiting:' + JSON.stringify(['keeper_ask', 'sangsu', askId])
}

function ask(askId: string): PendingAskItem {
  return makePendingAsk({ askId, prompt: '이대로 갈까요?', askedAt: ASKED_AT, workspaceId: WORKSPACE, pushedToOperator: true })
}

function approval(approvalId: string): PendingApprovalItem {
  return {
    approvalId, keeper: 'sangsu', toolCallId: `call-${approvalId}`, tool: 'tool_execute',
    args: '{"token":"secret-in-args"}', question: 'run with secret-in-question', because: '',
    askedAt: ASKED_AT, timeoutSec: 600, workspaceId: WORKSPACE, pushedToOperator: true, viewerCanAnswer: true, revision: `${approvalId}:${ASKED_AT}`,
  }
}

function gate(id: string, phase: string, waitsForPerson = true): PendingGateItem {
  return { id, keeper: 'sangsu', toolName: 'jira_write', phase, waitsForPerson, waitingSec: 3, requestedAt: ASKED_AT, workspaceId: WORKSPACE, pushedToOperator: true }
}

const goal = (goalId: string, updatedAt: string, pushedToOperator: boolean | null = true) =>
  gqlAwaitingGoal(goalId, { title: '알림을 제대로', updatedAt, pushedToOperator })

/** Commits one read of a list the way the shell does: its rows with its state. */
function read(source: HitlSourceKey, set: () => void, state: HitlSourceState = { kind: 'ok' }): void {
  batch(() => {
    set()
    hitlSourceStatus.value = { ...hitlSourceStatus.peek(), [source]: state }
  })
}

const readAsks = (...rows: PendingAskItem[]) => read('asks', () => { pendingAsks.value = rows })
const readApprovals = (...rows: PendingApprovalItem[]) => read('approvals', () => { pendingApprovals.value = rows })
const readGate = (...rows: PendingGateItem[]) => read('gate', () => { pendingGateApprovals.value = rows })

/** What a notification is about, without the number that tells two waits of one item apart. */
const about = (item: ShellNotification) => item.id.split('#')[0]
const ids = () => shellNotifications.value.map(about).sort()
const unread = () => shellNotifications.value.filter((item) => !item.read).map(about)

/** Lets every promise the watcher started settle. */
const settle = () => new Promise((resolve) => setTimeout(resolve, 0))

interface WorkerNotice { readonly data: unknown; readonly close: () => void }

/** The dashboard's worker registered in this browser, holding `notices`. */
function stubWorker(notices: WorkerNotice[], active: object | null = {}) {
  const shown: { title: string; options: NotificationOptions & { renotify?: boolean } }[] = []
  let listing: () => Promise<WorkerNotice[]> = async () => [...notices]
  const registration = {
    active,
    showNotification: vi.fn(async (title: string, options: NotificationOptions & { renotify?: boolean }) => {
      shown.push({ title, options })
      notices.push({ data: options.data, close: vi.fn() })
    }),
    getNotifications: vi.fn(() => listing()),
  }
  const container = Object.assign(new EventTarget(), { getRegistration: vi.fn(async () => registration) })
  Object.defineProperty(navigator, 'serviceWorker', { configurable: true, value: container })
  const click = (data: unknown) => {
    const plan = clickPlan(data, [{ url: 'https://masc.example/dashboard/' }])
    if (plan.kind !== 'focus') throw new Error('The open dashboard did not receive a click')
    container.dispatchEvent(new MessageEvent('message', { data: plan.message }))
  }
  return { shown, registration, click, listWith: (next: () => Promise<WorkerNotice[]>) => { listing = next } }
}

/** Notifications permitted, as the browser says it: the page reads the
 *  permission when it shows. */
function grant(): void {
  vi.stubGlobal('Notification', class {
    static permission = 'granted'
  })
  pushPermission.value = 'granted'
}

const waitNotice = (source: string, path: string): WorkerNotice => ({ data: { kind: 'wait', source, path }, close: vi.fn() })

describe('what began to wait for a person', () => {
  let waiting: WaitingNotifications

  beforeEach(() => {
    resetShellStateForTests()
    Object.defineProperty(navigator, 'locks', { configurable: true, value: browserLocks() })
    waiting = watchWaitingNotifications()
  })

  afterEach(() => {
    waiting.stop()
    Reflect.deleteProperty(navigator, 'locks')
    Reflect.deleteProperty(navigator, 'serviceWorker')
    vi.unstubAllGlobals()
    pushPermission.value = 'unsupported'
    setPushOpener(() => {})
    resetShellStateForTests()
    resetAuthStateForTests()
  })

  it('shows the same whole-character question in the Inbox notice and browser', async () => {
    authSession.value = makeSignedInSession()
    const worker = stubWorker([])
    grant()
    readAsks()
    const prefix = '질문 ' + '가'.repeat(135)
    const question = { ...ask('unicode'), prompt: '질문\n  ' + '가'.repeat(135) + '👩🏽‍💻 확인' }
    readAsks(question)
    await settle()
    const path = inboxItemPath('keeper_ask', 'unicode', 'sangsu')
    expect(shellNotifications.value).toMatchObject([{ href: path, body: prefix + '…' }])
    expect(worker.shown).toMatchObject([{ options: { body: prefix + '…', tag: waitNoticeTag(path) } }])
    expect(pendingAsks.value[0]?.prompt).toBe(question.prompt)
  })

  it('tells nothing that was waiting already, then each new item once with a link to it', async () => {
    authSession.value = makeSignedInSession()
    readAsks(ask('ask-1'))
    readApprovals(approval('ap-1'))
    readGate(gate('gate-1', 'queued'))
    await readAwaitingGoals(goal('goal-1', '2026-12-17T10:00:00Z'))
    expect(ids()).toEqual([])

    readAsks(ask('ask-1'), ask('ask-2'))
    readApprovals(approval('ap-1'), approval('ap-2'))
    readGate(gate('gate-1', 'queued'), gate('gate-2', 'queued'))
    await readAwaitingGoals(goal('goal-1', '2026-12-17T10:00:00Z'), goal('goal-2', '2026-12-17T11:00:00Z'))
    const links = () => Object.fromEntries(shellNotifications.value.map((item) => [item.href, [item.kind, item.at]]))
    const told = {
      '/work/inbox/ask-2?keeper=sangsu': ['ask', ASKED_AT * 1000],
      '/work/inbox/ap-2?source=tool_approval': ['approval', ASKED_AT * 1000],
      '/work/inbox/gate-2?source=channel_gate': ['approval', ASKED_AT * 1000],
      '/work/inbox/goal-2?source=goal_confirmation': ['approval', Date.parse('2026-12-17T11:00:00Z')],
    }
    expect(links()).toEqual(told)

    readAsks(ask('ask-1'), ask('ask-2'))
    expect(links()).toEqual(told)
  })

  it('opens each installation’s question without copying its prompt and closes only the answered notice', async () => {
    const notices: WorkerNotice[] = []
    const worker = stubWorker(notices)
    grant()
    authSession.value = makeSignedInSession({ role: 'admin' })
    const item = (declaration_id: string) => ({
      declaration_id, ask_id: 'same', title: 'Course', asked_at: ASKED_AT,
      context: 'private context', keeper: null,
      questions: [{ question_id: 'q', header: 'private topic', prompt: 'private source', mode: 'single',
        free_text: { allowed: true }, choices: [] }],
    })
    let asks: ReturnType<typeof item>[] = []
    vi.stubGlobal('fetch', async () => Response.json({ asks }))
    const read = async (...owners: string[]) => {
      asks = owners.map(item)
      expect((await readLaneAddonAsks('manual')).kind).toBe('value')
      await settle()
    }
    const destination = (id: string) => inboxItemPath('addon_ask', JSON.stringify([id, 'same']))
    try {
      await read()
      await read('one')
      await read('one', 'two')
      await read('two', 'one')
      expect(worker.shown).toHaveLength(2)
      for (const owner of ['one', 'two']) {
        const path = destination(owner)
        expect(worker.shown).toContainEqual({ title: 'Course', options: expect.objectContaining({
          tag: waitNoticeTag(path), data: expect.objectContaining({ kind: 'wait', source: 'addon_asks', path }),
        }) })
      }
      expect(JSON.stringify(worker.shown)).not.toContain('private')
      await read('two')
      expect(notices[0]?.close).toHaveBeenCalledOnce()
      expect(notices[1]?.close).not.toHaveBeenCalled()
      expect(shellNotifications.value.filter(item => !item.read).map(item => item.href)).toEqual([destination('two')])
      authSession.value = makeSignedInSession({ role: 'worker' })
      expect(shellNotifications.value).toEqual([])
      await read('two', 'shared')
      expect(notices[1]?.close).toHaveBeenCalledOnce()
      expect(worker.shown).toHaveLength(2)
      expect(shellNotifications.value).toEqual([])
      authSession.value = makeSignedInSession({ role: 'admin' })
      await read('three')
      expect(worker.shown).toHaveLength(2)
      await read('three', 'four')
      expect(shellNotifications.value.map(item => item.href)).toEqual([destination('four')])
    } finally {
      resourceCache.clearKey(LANE_ADDON_ASKS_KEY)
    }
  })

  it('does not count a change of permissions or an installation read as a Keeper read', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    readAsks(ask('before'))
    waiting.reset()
    authSession.value = makeSignedInSession({ accountId: 'other', role: 'admin' })
    vi.stubGlobal('fetch', async () => Response.json({ asks: [] }))
    try {
      expect((await readLaneAddonAsks('manual')).kind).toBe('value')
      readAsks(ask('already-here'))
      expect(shellNotifications.value).toEqual([])
      readAsks(ask('already-here'), ask('new'))
      authSession.value = makeSignedInSession({ accountId: 'other', role: 'worker' })
      expect(ids()).toEqual([waitId('new')])
    } finally {
      resourceCache.clearKey(LANE_ADDON_ASKS_KEY)
    }
  })

  it('keeps what a held call would send out of the notification', () => {
    readApprovals()
    readApprovals(approval('ap-1'))
    const [told] = shellNotifications.value
    expect(`${told!.title} ${told!.body}`).toContain('tool_execute')
    expect(`${told!.title} ${told!.body}`).not.toContain('secret')
  })

  it('changes the language of waiting rows without replaying them or exposing a tool call', async () => {
    authSession.value = makeSignedInSession()
    const previous = userPrefs.peek().language
    const dispose = initUserPrefs()
    const worker = stubWorker([])
    try {
      updateUserPrefs({ language: 'en' })
      grant()
      readAsks()
      readApprovals()
      readGate()
      await readAwaitingGoals()
      readAsks(ask('question'))
      readApprovals(approval('held'))
      readGate(gate('same', 'blocked'))
      await readAwaitingGoals(goal('goal', '2026-12-18T00:00:00Z'))
      await settle()

      const gateTag = waitNoticeTag(inboxItemPath('channel_gate', 'same'))
      const approvalTag = waitNoticeTag(inboxItemPath('tool_approval', 'held'))
      expect(worker.shown).toHaveLength(4)
      expect(worker.shown.find(row => row.options.tag === gateTag)?.options.body).toContain('Auto Judge stopped')
      expect(worker.shown.find(row => row.options.tag === approvalTag)?.title).toContain('Tool approval')
      expect(worker.shown.some(row => row.options.body === ask('question').prompt)).toBe(true)
      expect(worker.shown.some(row => row.options.body === '알림을 제대로')).toBe(true)
      expect(JSON.stringify(worker.shown)).not.toContain('secret')
      const identity = () => shellNotifications.value.map(({ id, href, read, at }) => ({ id, href, read, at }))
      const before = identity()
      updateUserPrefs({ language: 'ko' })
      readGate(gate('same', 'blocked'))
      await settle()
      expect(identity()).toEqual(before)
      expect(worker.shown).toHaveLength(4)
      expect(shellNotifications.value.find(row => row.href === inboxItemPath('channel_gate', 'same'))?.body)
        .toContain('자동 판정이 멈췄습니다')
      expect(JSON.stringify(shellNotifications.value)).not.toContain('secret')

      readGate(gate('same', 'human_required'))
      await settle()
      expect(worker.shown).toHaveLength(5)
      expect(worker.shown.at(-1)?.options).toMatchObject({ tag: gateTag, body: expect.stringContaining('사람에게') })
      expect(shellNotifications.value.filter(row => row.wait?.source === 'gate' && !row.read).map(about))
        .toEqual(['approval:gate:same:human_required'])
    } finally {
      updateUserPrefs({ language: previous })
      dispose()
    }
  })

  it('shows a browser notification whose click opens the item', async () => {
    const shown: { title: string; options: NotificationOptions; onclick: null | (() => void); close: () => void }[] = []
    vi.stubGlobal('Notification', class {
      static permission = 'granted'
      onclick: null | (() => void) = null
      readonly close = vi.fn()
      constructor(readonly title: string, readonly options: NotificationOptions) { shown.push(this) }
    })
    pushPermission.value = 'granted'
    const open = vi.fn()
    setPushOpener(open)
    readApprovals(approval('ap-0'))
    readApprovals(approval('ap-0'), approval('ap-1'))
    await settle()
    expect(shown.map((item) => item.title)).toEqual(['도구 승인 요청 · sangsu'])
    // One tag per Inbox item, as the worker gives a pushed wait: other tabs and
    // pushes replace this notice instead of adding theirs.
    expect(shown[0]!.options).toMatchObject({ tag: 'masc.wait:/work/inbox/ap-1?source=tool_approval', renotify: true })
    expect(unread()).toHaveLength(1)
    shown[0]!.onclick?.()
    expect(open).toHaveBeenCalledWith('/work/inbox/ap-1?source=tool_approval')
    expect(unread()).toEqual([])
    expect(shown[0]!.close).toHaveBeenCalledOnce()

    readApprovals()
    readApprovals(approval('ap-1'))
    await settle()
    expect(shown).toHaveLength(2)
    const nextVisit = vi.fn()
    setPushOpener(nextVisit)
    shown[1]!.onclick?.()
    expect(shown[1]!.close).toHaveBeenCalledOnce()
    expect(nextVisit).not.toHaveBeenCalled()
    expect(open).toHaveBeenCalledOnce()
    expect(unread()).toHaveLength(1)
  })

  it('reads one worker display, never a later wait for the same decision or a different tab’s row', async () => {
    const worker = stubWorker([])
    const stop = listenForWorkerOpens()
    const open = vi.fn()
    setPushOpener(open)
    const path = inboxItemPath('channel_gate', 'again')
    try {
      grant()
      readGate()
      readGate(gate('again', 'human_required'))
      await settle()
      const first: unknown = worker.shown[0]?.options.data
      readGate()
      await settle()
      readGate(gate('again', 'human_required'), gate('other', 'queued'), gate('other', 'queued'))
      await settle()
      const pending = pendingGateApprovals.peek().map(row => ({ ...row }))
      expect(pending).toHaveLength(3)
      const display = worker.shown.slice(1).find(row => row.options.tag === waitNoticeTag(path))
      const current = readWaitNoticeData(display?.options.data)
      expect(worker.shown).toHaveLength(3)
      expect(current).toMatchObject({ path, pageNoticeId: expect.any(String) })
      expect(current).not.toEqual(first)
      const both = ['approval:gate:again:human_required', 'approval:gate:other:queued']
      expect(unread().sort()).toEqual(both)
      worker.click(first)
      worker.click({ kind: 'wait', source: 'gate', path })
      worker.click({ kind: 'wait', source: 'gate', path, pageNoticeId: 'another-tab' })
      expect(open.mock.calls).toEqual([[path], [path], [path]])
      worker.click({ ...current, path: inboxItemPath('channel_gate', 'other') })
      expect(unread().sort()).toEqual(both)
      worker.click(current)
      expect(open).toHaveBeenLastCalledWith(path)
      expect(unread()).toEqual(['approval:gate:other:queued'])
      expect(pendingGateApprovals.peek()).toEqual(pending)
      readGate(...pending)
      await settle()
      expect(worker.shown).toHaveLength(3)
      expect(unread()).toEqual(['approval:gate:other:queued'])
    } finally {
      stop()
    }
  })

  it('shows a wait through the dashboard worker where it is registered', async () => {
    const worker = stubWorker([])
    grant()
    readApprovals()
    readApprovals(approval('ap-1'))
    await settle()
    expect(worker.shown).toHaveLength(1)
    expect(worker.shown[0]!.options).toMatchObject({
      tag: 'masc.wait:/work/inbox/ap-1?source=tool_approval',
      renotify: true,
      data: { kind: 'wait', source: 'approvals', path: '/work/inbox/ap-1?source=tool_approval' },
    })
  })

  it('closes a Keeper-specific notice on its own and a legacy notice only when both questions end', async () => {
    const one = ask('shared')
    const two = { ...one, keeper: 'beta' }
    const first = waitNotice('asks', '/work/inbox/shared?keeper=sangsu')
    const second = waitNotice('asks', '/work/inbox/shared?keeper=beta')
    const legacy = waitNotice('asks', '/work/inbox/shared')
    const notices: WorkerNotice[] = []
    stubWorker(notices)
    readAsks()
    await settle()
    readAsks(one, two)
    await settle()
    expect(unread()).toHaveLength(2)
    notices.push(first, second, legacy)
    readAsks(two)
    await settle()
    expect(first.close).toHaveBeenCalledOnce()
    expect(second.close).not.toHaveBeenCalled()
    expect(legacy.close).not.toHaveBeenCalled()
    expect(shellNotifications.value.filter(n => !n.read).map(n => n.href)).toEqual(['/work/inbox/shared?keeper=beta'])
    readAsks()
    await settle()
    expect(unread()).toHaveLength(0)
    expect(second.close).toHaveBeenCalledOnce()
    expect(legacy.close).toHaveBeenCalledOnce()
  })

  it('closes the notice of a wait that ended, and of nothing else', async () => {
    const ended = waitNotice('asks', '/work/inbox/ask-1')
    const others = [
      waitNotice('asks', '/work/inbox/ask-2'),
      waitNotice('approvals', '/work/inbox/ask-1'),
      { data: { kind: 'shell', path: '/work/inbox/ask-1' }, close: vi.fn() },
    ]
    stubWorker([ended, ...others])
    readAsks(ask('ask-1'), ask('ask-2'))
    await settle()
    expect(ended.close).not.toHaveBeenCalled()
    readAsks(ask('ask-2'))
    await settle()
    expect(ended.close).toHaveBeenCalledOnce()
    for (const other of others) expect(other.close).not.toHaveBeenCalled()
  })

  it('on its first read of a list closes what ended while the dashboard was closed', async () => {
    const gone = waitNotice('asks', '/work/inbox/ask-old')
    const kept = [waitNotice('asks', '/work/inbox/ask-1'), waitNotice('approvals', '/work/inbox/ap-old?source=tool_approval')]
    stubWorker([gone, ...kept])
    readAsks(ask('ask-1'))
    await settle()
    expect(gone.close).toHaveBeenCalledOnce()
    // The approvals list was not read: nothing is known of its waits.
    for (const notice of kept) expect(notice.close).not.toHaveBeenCalled()
  })

  it('tells a Gate row again when its phase changes, closing its notice before', async () => {
    const notices: WorkerNotice[] = []
    const worker = stubWorker(notices)
    grant()
    readGate()
    readGate(gate('gate-1', 'queued'))
    await settle()
    readGate(gate('gate-1', 'human_required'))
    await settle()
    expect(worker.shown.map((item) => item.options.tag)).toEqual([
      'masc.wait:/work/inbox/gate-1?source=channel_gate',
      'masc.wait:/work/inbox/gate-1?source=channel_gate',
    ])
    // Closed so the new one sounds where tags are ignored; the new one stays.
    expect(notices.map((notice) => vi.mocked(notice.close).mock.calls.length)).toEqual([1, 0])
  })

  it('keeps only the current Gate decision when an earlier list arrives late', async () => {
    const notices: WorkerNotice[] = []
    const worker = stubWorker(notices)
    grant()
    readGate()
    await settle()
    let finish = () => {}
    worker.registration.getNotifications.mockImplementationOnce(() => new Promise<WorkerNotice[]>((resolve) => {
      finish = () => resolve([...notices])
    }))
    readGate(gate('g', 'queued'))
    await settle()
    readGate(gate('g', 'blocked'))
    await settle()
    finish()
    await settle()
    const current = shellNotifications.value.find(item => !item.read)
    expect(unread()).toEqual(['approval:gate:g:blocked'])
    expect(worker.shown.map(item => item.options.body)).toEqual([current?.body])
    expect(notices).toHaveLength(1)
    expect(notices[0]!.close).not.toHaveBeenCalled()
  })

  it('drops superseded waits even when a Gate returns to the original phase', async () => {
    const worker = stubWorker([])
    grant()
    readGate()
    readGate(gate('g', 'queued'))
    readGate(gate('g', 'blocked'))
    readGate(gate('g', 'queued'))
    await settle()
    expect(unread()).toEqual(['approval:gate:g:queued'])
    expect(worker.shown).toHaveLength(1)
  })

  it.each(['reset', 'stop'] as const)('does not close a new account’s notice on a late list after %s', async action => {
    const worker = stubWorker([])
    grant()
    readAsks()
    await settle()
    const next = waitNotice('asks', '/work/inbox/ask-1?keeper=sangsu')
    let finish = () => {}
    worker.registration.getNotifications.mockImplementationOnce(() => new Promise<WorkerNotice[]>((resolve) => {
      finish = () => resolve([next])
    }))
    readAsks(ask('ask-1'))
    await settle()
    waiting[action]()
    finish()
    await settle()
    expect(next.close).not.toHaveBeenCalled()
    expect(worker.shown).toHaveLength(0)
  })

  it('shows from the page while the worker is still installing', async () => {
    const worker = stubWorker([], null)
    const pageNotices: unknown[] = []
    vi.stubGlobal('Notification', class {
      static permission = 'granted'
      onclick: null | (() => void) = null
      onclose: null | (() => void) = null
      readonly close = vi.fn()
      constructor(title: string) { pageNotices.push(title) }
    })
    pushPermission.value = 'granted'
    readAsks()
    readAsks(ask('ask-8'))
    await settle()
    expect(worker.registration.showNotification).not.toHaveBeenCalled()
    expect(pageNotices).toHaveLength(1)
  })

  it('shows from the page when the worker refuses to show', async () => {
    const worker = stubWorker([])
    worker.registration.showNotification.mockRejectedValueOnce(new TypeError('refused'))
    const pageNotices: unknown[] = []
    vi.stubGlobal('Notification', class {
      static permission = 'granted'
      onclick: null | (() => void) = null
      onclose: null | (() => void) = null
      readonly close = vi.fn()
      constructor(title: string) { pageNotices.push(title) }
    })
    pushPermission.value = 'granted'
    readAsks()
    readAsks(ask('ask-9'))
    await settle()
    expect(worker.registration.showNotification).toHaveBeenCalledOnce()
    expect(pageNotices).toHaveLength(1)
  })

  it('without the worker, closes the notice this tab showed when its wait ends', async () => {
    const shown: { close: ReturnType<typeof vi.fn> }[] = []
    vi.stubGlobal('Notification', class {
      static permission = 'granted'
      onclick: null | (() => void) = null
      onclose: null | (() => void) = null
      readonly close = vi.fn()
      constructor() { shown.push(this) }
    })
    pushPermission.value = 'granted'
    readAsks()
    readAsks(ask('ask-7'))
    await settle()
    expect(shown).toHaveLength(1)
    readAsks()
    await settle()
    expect(shown[0]!.close).toHaveBeenCalledOnce()
  })

  it('leaves a wait to the push where an Admin\'s browser receives them', async () => {
    const worker = stubWorker([])
    Object.assign(worker.registration, { pushManager: { getSubscription: async () => ({ endpoint: 'https://push.example/x' }) } })
    grant()
    authSession.value = makeSignedInSession()
    readAsks()
    readAsks(ask('ask-1'))
    await settle()
    expect(worker.shown).toHaveLength(0)
    expect(unread()).toEqual([waitId('ask-1')])
    // A session that is not an Admin gets no push, so the page tells it.
    authSession.value = makeSignedInSession({ role: 'worker' })
    readAsks(ask('ask-1'), ask('ask-2'))
    await settle()
    expect(worker.shown.map((item) => item.options.tag)).toEqual(['masc.wait:/work/inbox/ask-2?keeper=sangsu'])
  })

  it('leaves to the push only the waits whose rows say the server pushes them', async () => {
    const worker = stubWorker([])
    Object.assign(worker.registration, { pushManager: { getSubscription: async () => ({ endpoint: 'https://push.example/x' }) } })
    grant()
    authSession.value = makeSignedInSession()
    readAsks()
    readApprovals()
    readGate()
    await readAwaitingGoals()
    // In each list a wait the server pushes, and one of a person's Keeper or
    // one whose Keeper the server cannot name.
    readAsks(ask('ask-pushed'), { ...ask('ask-of-a-person'), pushedToOperator: false })
    readApprovals(approval('ap-pushed'), { ...approval('ap-unsaid'), pushedToOperator: null })
    readGate(gate('gate-pushed', 'queued'), { ...gate('gate-of-a-person', 'queued'), pushedToOperator: false })
    await readAwaitingGoals(goal('goal-pushed', '2026-12-18T00:00:00Z'), goal('goal-unsaid', '2026-12-18T00:00:00Z', null))
    await settle()
    expect(worker.shown.map((item) => item.options.tag).sort()).toEqual([
      waitNoticeTag(inboxItemPath('keeper_ask', 'ask-of-a-person', 'sangsu')),
      waitNoticeTag(inboxItemPath('tool_approval', 'ap-unsaid')),
      waitNoticeTag(inboxItemPath('channel_gate', 'gate-of-a-person')),
      waitNoticeTag(inboxItemPath('goal_confirmation', 'goal-unsaid')),
    ].sort())
  })

  it('keeps a workspace behind a path prefix to its own tab\'s notices', async () => {
    const rootNotice = waitNotice('asks', '/work/inbox/ask-root')
    const worker = stubWorker([rootNotice])
    Object.assign(worker.registration, { pushManager: { getSubscription: async () => ({ endpoint: 'https://push.example/x' }) } })
    const pageNotices: string[] = []
    vi.stubGlobal('Notification', class {
      static permission = 'granted'
      onclick: null | (() => void) = null
      onclose: null | (() => void) = null
      readonly close = vi.fn()
      constructor(title: string) { pageNotices.push(title) }
    })
    pushPermission.value = 'granted'
    authSession.value = makeSignedInSession()
    workspaceTargets.value = [{ id: 'default', label: 'Default' }, { id: 'b', label: 'B', baseUrl: '/ws/b' }]
    activeWorkspaceId.value = 'b'
    readAsks()
    readAsks(ask('ask-1'))
    await settle()
    // Told by the tab, not through the root server's worker; the root's
    // notice is neither listed nor closed by this workspace's first read.
    expect(pageNotices).toHaveLength(1)
    expect(worker.shown).toHaveLength(0)
    expect(worker.registration.getNotifications).not.toHaveBeenCalled()
    expect(rootNotice.close).not.toHaveBeenCalled()
  })
  it('reads the permission when it shows: another tab may have been granted it', async () => {
    const worker = stubWorker([])
    vi.stubGlobal('Notification', class {
      static permission = 'granted'
    })
    pushPermission.value = 'default'
    readAsks()
    readAsks(ask('ask-3'))
    await settle()
    expect(worker.shown).toHaveLength(1)
    expect(pushPermission.value).toBe('granted')
  })

  it('tells nothing from a tab that does not lead', async () => {
    const worker = stubWorker([])
    Object.defineProperty(navigator, 'locks', { configurable: true, value: { request: () => new Promise(() => {}) } })
    const stopLead = leadWaitNotices()
    try {
      grant()
      readAsks()
      readAsks(ask('ask-1'))
      await settle()
      expect(worker.shown).toHaveLength(0)
      expect(unread()).toEqual([waitId('ask-1')])
    } finally {
      stopLead()
      Reflect.deleteProperty(navigator, 'locks')
    }
  })

  it('after the first read, leaves a notice that came while the list was read', async () => {
    const notices: WorkerNotice[] = []
    stubWorker(notices)
    readAsks(ask('ask-1'))
    await settle()
    // A push for ask-9 lands; the read that drops ask-1 left before it began.
    const pushed = waitNotice('asks', '/work/inbox/ask-9')
    const ended = waitNotice('asks', '/work/inbox/ask-1')
    notices.push(pushed, ended)
    readAsks()
    await settle()
    expect(ended.close).toHaveBeenCalledOnce()
    expect(pushed.close).not.toHaveBeenCalled()
  })

  it('closes nothing for an account or workspace it no longer reads', async () => {
    const notice = waitNotice('asks', '/work/inbox/ask-1')
    const worker = stubWorker([notice])
    let answer: (notices: WorkerNotice[]) => void = () => {}
    worker.listWith(() => new Promise((resolve) => { answer = resolve }))
    readAsks(ask('ask-1'))
    await settle()
    waiting.reset()
    answer([notice])
    await settle()
    expect(notice.close).not.toHaveBeenCalled()
  })

  it.each(['shared', 'missing', 'refused'])('preserves a push when the browser replaces matching tags with %s locks', async mode => {
    const locks = browserLocks()
    const refused = { request: async () => { throw new DOMException('No access', 'SecurityError') } }
    Object.defineProperty(navigator, 'locks', {
      configurable: true,
      value: mode === 'shared' ? locks : mode === 'refused' ? refused : undefined,
    })
    const notices: WorkerNotice[] = []
    const worker = stubWorker(notices)
    // Native replacement happens before showNotification resolves. It does
    // not consult the page id in the notification data.
    const visible = new Map<string, WorkerNotice>()
    const display = (tag: string, data: unknown): WorkerNotice => {
      const notice: WorkerNotice = { data, close: vi.fn(() => {
        if (visible.get(tag) === notice) visible.delete(tag)
      }) }
      visible.set(tag, notice)
      return notice
    }
    worker.listWith(async () => [...visible.values()])
    let finish = () => {}
    worker.registration.showNotification.mockImplementationOnce((_title, options) => new Promise<void>(resolve => {
      finish = () => {
        if (options.tag === undefined) throw new Error('A wait needs a replacement tag')
        display(options.tag, options.data)
        resolve()
      }
    }))
    grant()
    readAsks()
    readAsks(ask('ask-5'))
    await settle()
    expect(worker.registration.showNotification).toHaveBeenCalledOnce()
    readAsks()
    await settle()
    const path = inboxItemPath('keeper_ask', 'ask-5', 'sangsu')
    const tag = waitNoticeTag(path)
    // A worker with Web Locks can also meet a page that was refused one.
    const pushed = locks.request(tag, async () => display(tag, { kind: 'wait', source: 'asks', path }))
    await settle()
    expect(visible.size).toBe(mode === 'shared' ? 0 : 1)
    finish()
    const latest = await pushed
    await settle()
    expect([...visible.values()]).toEqual([latest])
    expect(latest.close).not.toHaveBeenCalled()
  })

  it('closes only its own late notice when a push arrived for the same address', async () => {
    const notices: WorkerNotice[] = []
    const worker = stubWorker(notices)
    let finish = () => {}
    worker.registration.showNotification.mockImplementationOnce((_title, options) => new Promise<void>((resolve) => {
      finish = () => {
        notices.push({ data: options.data, close: vi.fn() })
        resolve()
      }
    }))
    grant()
    readAsks()
    readAsks(ask('ask-5'))
    await settle()
    readAsks()
    await settle()
    const pushed = waitNotice('asks', '/work/inbox/ask-5?keeper=sangsu')
    notices.push(pushed)
    finish()
    await settle()
    expect(notices).toHaveLength(2)
    expect(notices[1]!.close).toHaveBeenCalledOnce()
    expect(pushed.close).not.toHaveBeenCalled()
  })

  it('keeps the notice of a wait that began again while the browser listed notices', async () => {
    const notice = waitNotice('asks', '/work/inbox/ask-1')
    const worker = stubWorker([notice])
    readAsks(ask('ask-1'))
    await settle()
    let answer: (notices: WorkerNotice[]) => void = () => {}
    worker.listWith(() => new Promise((resolve) => { answer = resolve }))
    readAsks()
    await settle()
    // The browser is listing its notices when the item waits again.
    expect(worker.registration.getNotifications).toHaveBeenCalledTimes(2)
    readAsks(ask('ask-1'))
    answer([notice])
    await settle()
    expect(notice.close).not.toHaveBeenCalled()
  })

  it('marks an item read when it no longer waits', () => {
    readAsks()
    readAsks(ask('ask-1'), ask('ask-2'))
    expect(unread()).toHaveLength(2)
    readAsks(ask('ask-2'))
    expect(ids()).toHaveLength(2)
    expect(unread()).toEqual([waitId('ask-2')])
  })

  it('leaves out a Gate row that waits for the Auto Judge, and tells it each time a person is needed', () => {
    readGate()
    readGate(gate('gate-1', 'queued', false))
    readGate(gate('gate-1', 'judging', false))
    expect(ids()).toEqual([])
    readGate(gate('gate-1', 'human_required'))
    expect(ids()).toEqual(['approval:gate:gate-1:human_required'])
    readGate(gate('gate-1', 'blocked'))
    expect(unread()).toEqual(['approval:gate:gate-1:blocked'])
    // Asked to judge again, the judge stops again.
    readGate(gate('gate-1', 'judging', false))
    expect(unread()).toEqual([])
    readGate(gate('gate-1', 'blocked'))
    expect(unread()).toEqual(['approval:gate:gate-1:blocked'])
  })

  it('tells a Goal once per wait, not per edit while it waits', async () => {
    authSession.value = makeSignedInSession()
    await readAwaitingGoals()
    await readAwaitingGoals(goal('goal-1', '2026-12-17T10:00:00Z'))
    await readAwaitingGoals(goal('goal-1', '2026-12-17T10:30:00Z'))
    expect(ids()).toHaveLength(1)
    await readAwaitingGoals()
    expect(unread()).toEqual([])
    await readAwaitingGoals(goal('goal-1', '2026-12-17T12:00:00Z'))
    expect(unread()).toEqual(['approval:goal:goal-1'])
    expect(ids()).toHaveLength(2)
  })

  it('reads nothing into a list that was not read or failed, and still tells what came meanwhile', () => {
    readAsks(ask('ask-1'))
    // A credential refresh empties the lists and marks them unread.
    read('asks', () => { pendingAsks.value = [] }, { kind: 'unread' })
    read('asks', () => {}, { kind: 'failed', message: 'offline' })
    expect(ids()).toEqual([])
    readAsks(ask('ask-1'), ask('ask-2'))
    expect(ids()).toEqual([waitId('ask-2')])
  })

  it('primes again after a reset', () => {
    readAsks()
    waiting.reset()
    readAsks(ask('ask-1'))
    expect(ids()).toEqual([])
    readAsks(ask('ask-1'), ask('ask-2'))
    expect(ids()).toEqual([waitId('ask-2')])
  })
})
