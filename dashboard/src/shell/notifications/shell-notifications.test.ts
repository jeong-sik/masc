// @vitest-environment happy-dom
import { batch } from '@preact/signals-react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render } from '@testing-library/react'
import { h } from '../../lib/html'
import type { UiLang } from '../../lib/ui-language'
import { USER_PREFS_STORAGE_KEY, initUserPrefs, savedUiLanguage, updateUserPrefs, userPrefs, userPrefsSaved } from '../../lib/user-prefs'
import { activeWorkspaceId, authSession, bumpSessionEpoch, resetAuthStateForTests, workspaceTargets } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { currentRoute, resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { setDocumentHidden } from '../../test-support/document-hidden'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlKeeperAskFromRest,
  gqlKeeperAsksListData,
  gqlScheduleRequestFromRest,
  gqlScheduledAutomationPageData,
} from '../../test-support/gate-graphql'
import { makePendingAsk } from '../../test-support/pending-ask'
import { NotificationsOverlayBody } from '../notifications-overlay'
import { activeOverlay, hitlSourceStatus, pendingAsks, resetShellStateForTests } from '../shell-state'
import { TopBar } from '../top-bar'
import { resetNotificationEngine } from './engine'
import { installShellNotifications, refreshShellNotifications } from './install'
import { pushPermission, showPushNotification } from './push'
import { pushLanguage, sharePushLanguage } from './push-language'
import {
  addShellNotifications,
  clearShellNotifications,
  markShellNotificationRead,
  shellNotifications,
  unreadNotificationCount,
} from './store'

function json(payload: unknown, status = 200): Response {
  return new Response(JSON.stringify(payload), { status, headers: { 'content-type': 'application/json' } })
}

/** What the four feeds answer. A test changes it between two refreshes. */
const world: {
  posts: unknown[]
  tasks: unknown[]
  asks: unknown[]
  schedules: unknown[]
} = { posts: [], tasks: [], asks: [], schedules: [] }

const T0 = '2026-12-11T06:00:00.000Z'
const T1 = '2026-12-11T07:00:00.000Z'
const T2 = '2026-12-11T07:30:00.000Z'

function post(id: string, createdAt: string, over: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    postId: id,
    author: 'sangsu',
    title: `글 ${id}`,
    body: '',
    postKind: 'HUMAN',
    replyCount: 0,
    createdAtIso: createdAt,
    ...over,
  }
}

function task(id: string, status: string, updatedAt: string): Record<string, unknown> {
  const lifecycle =
    status === 'todo'
      ? { __typename: 'TaskTodo', todo: true }
      : status === 'claimed'
        ? { __typename: 'TaskClaimed', assigneeName: 'sangsu' }
        : status === 'in_progress'
          ? { __typename: 'TaskInProgress', assigneeName: 'sangsu' }
          : status === 'awaiting_verification'
            ? { __typename: 'TaskAwaitingVerification', assigneeName: 'sangsu', verificationId: `vrf-${id}` }
            : status === 'done'
              ? { __typename: 'TaskDone', assigneeName: 'sangsu' }
              : { __typename: 'TaskCancelled', cancelledBy: 'sangsu' }
  return {
    taskId: id,
    title: `작업 ${id}`,
    lastTransitionAt: updatedAt,
    lifecycle,
    unansweredRejection: null,
  }
}

function ask(askId: string): Record<string, unknown> {
  return {
    ask_id: askId,
    keeper: 'sangsu',
    asked_at: 1_796_960_000,
    questions: [{ question_id: 'q1', header: '결정', prompt: '이 대로 갈까요', mode: 'single', choices: [] }],
  }
}

function captureBrowserNotices() {
  const shown: { onclick: (() => void) | null; close: () => void }[] = []
  vi.stubGlobal('Notification', class {
    static permission = 'granted'
    onclick: (() => void) | null = null
    close = vi.fn()
    constructor() { shown.push(this) }
  })
  return shown
}

describe('shell notifications · feeds to badge to panel', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetRouterForTests('/pulse')
    resetShellStateForTests()
    resetNotificationEngine()
    resourceCache.clearAll()
    clearShellNotifications()
    pushPermission.value = 'unsupported'
    authSession.value = makeSignedInSession()
    world.posts = [post('p-1', T0)]
    world.tasks = [task('task-1', 'in_progress', T0)]
    world.asks = [ask('ask-1'), ask('ask-2')]
    world.schedules = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'FeedBoardPostsQuery') return json({ data: { boardPosts: { edges: world.posts.map((node) => ({ node })), unreadableSources: [] } } })
      if (gql?.op === 'FeedTasksQuery') {
        return json({ data: { tasks: { __typename: 'TasksSnapshot', currentTasks: world.tasks } } })
      }
      if (gql?.op === 'KeeperAsksOpenQuery') {
        return json({
          data: gqlKeeperAsksListData(
            (world.asks as readonly Record<string, unknown>[]).map(gqlKeeperAskFromRest),
          ),
        })
      }
      if (gql?.op === 'KeeperAskResolutionQuery') {
        return json({ data: gqlKeeperAsksListData([]) })
      }
      if (gql?.op === 'ScheduledAutomationPageQuery') {
        const reqs = (world.schedules as readonly Record<string, unknown>[]).map(gqlScheduleRequestFromRest)
        return json({ data: gqlScheduledAutomationPageData(reqs) })
      }
      return json({})
    }))
  })

  afterEach(() => {
    vi.unstubAllGlobals()
    render(null, { container })
    container.remove()
  })

  it('primes on the first read, then reports each of the four kinds once', async () => {
    const quietSchedule = { schedule_id: 'sched-1', status: 'scheduled', payload_keeper_name: 'sangsu', payload_summary: '순찰' }
    world.schedules = [quietSchedule]
    await refreshShellNotifications('manual')
    expect(shellNotifications.value).toEqual([])

    // A Task moves to verification and another one enters the list: no event.
    world.tasks = [task('task-1', 'awaiting_verification', T1), task('task-9', 'awaiting_verification', T1)]
    await refreshShellNotifications('manual')
    expect(shellNotifications.value).toEqual([])

    // The world moves on all four feeds.
    world.posts = [post('p-2', T2), post('p-1', T0, { replyCount: 2 })]
    world.tasks = [task('task-1', 'done', T2), task('task-9', 'in_progress', T2)]
    world.asks = [ask('ask-1'), ask('ask-3')]
    world.schedules = [{
      ...quietSchedule,
      last_wake: { attempt_id: 'att-1', status: 'succeeded', finished_at_iso: T2 },
    }]
    await refreshShellNotifications('manual')

    expect([...shellNotifications.value.map((item) => item.id)].sort()).toEqual([
      'ask:settled:["keeper_ask","sangsu","ask-2"]',
      'board:comment:p-1:2',
      'board:post:p-2',
      'schedule:run:sched-1:att-1:delivered',
      'task:returned:["task-9","vrf-task-9"]',
      `task:verdict:task-1:${T2}`,
    ])
    expect(shellNotifications.value.every((item) => !item.read)).toBe(true)
    expect(unreadNotificationCount.value).toBe(6)
    // Listed by when it happened, not by which feed answered first.
    const times = shellNotifications.value.map((item) => item.at)
    expect(times).toEqual([...times].sort((a, b) => b - a))

    // Reading the same world again adds nothing.
    await refreshShellNotifications('manual')
    expect(shellNotifications.value).toHaveLength(6)
  })

  it('translates existing notices in place and delivers new ones in the current language', async () => {
    const previous = userPrefs.peek().language
    const dispose = initUserPrefs()
    const sent: { title: string; body: string | undefined }[] = []
    vi.stubGlobal('Notification', class {
      static permission = 'granted'
      constructor(title: string, options: NotificationOptions) { sent.push({ title, body: options.body }) }
    })
    pushPermission.value = 'granted'
    const schedule = { schedule_id: 'sched-1', status: 'scheduled', payload_keeper_name: 'sangsu', payload_summary: '내 순찰' }
    const identity = () => shellNotifications.value.map(({ id, at, href, read }) => ({ id, at, href, read }))
    try {
      updateUserPrefs({ language: 'en' })
      world.schedules = [schedule]
      await refreshShellNotifications('manual')
      world.posts = [post('p-2', T2), post('p-1', T0, { replyCount: 1 })]
      world.asks = [ask('ask-1')]
      world.schedules = [{
        ...schedule,
        last_wake: { attempt_id: 'att-1', status: 'succeeded', finished_at_iso: T2 },
      }]
      await refreshShellNotifications('manual')
      markShellNotificationRead('board:post:p-2')
      const initial = identity()
      expect(initial).toHaveLength(4)
      expect(sent).toHaveLength(4)
      expect(sent).toContainEqual({ title: 'New post · sangsu', body: '글 p-2' })
      expect(unreadNotificationCount.value).toBe(3)
      const ui = render(h(NotificationsOverlayBody, {}), { container })
      const panel = () => ui.getAllByTestId('notification-item').map(row => row.textContent).join(' ')
      expect(panel()).toContain('New post · sangsu')
      expect(panel()).toContain('1 reply to “글 p-1”')
      expect(panel()).toContain('Check Inbox for details')
      expect(panel()).toContain('내 순찰 — Delivered · turn unconfirmed')

      await act(async () => { updateUserPrefs({ language: 'ko' }) })
      expect(panel()).toContain('새 글 · sangsu')
      expect(panel()).toContain('「글 p-1」에 답글이 1건')
      expect(panel()).toContain('「승인 · 질문」')
      expect(panel()).toContain('내 순찰 — 전달 성공 · 턴 확인 전')
      expect(identity()).toEqual(initial)
      await act(async () => { await refreshShellNotifications('manual') })
      expect(identity()).toEqual(initial)
      expect(unreadNotificationCount.value).toBe(3)
      expect(sent).toHaveLength(4)

      world.posts = [post('p-2', T2), post('p-1', T0, { replyCount: 3 })]
      await act(async () => { await refreshShellNotifications('manual') })
      expect(panel()).toContain('「글 p-1」에 답글이 2건')
      await act(async () => { updateUserPrefs({ language: 'en' }) })
      expect(panel()).toContain('2 replies to “글 p-1”')
      expect(panel()).toContain('글 p-2')
      expect(shellNotifications.value).toHaveLength(5)
      expect(sent).toHaveLength(5)
      expect(sent[4]?.body).toBe('「글 p-1」에 답글이 2건 달렸습니다.')
    } finally {
      pushPermission.value = 'unsupported'
      await act(async () => { updateUserPrefs({ language: previous }) })
      dispose()
    }
  })

  it('notifies two submissions once each and keeps the Task when language and delivery change', async () => {
    const previous = userPrefs.peek().language
    const dispose = initUserPrefs()
    const rejected = (verificationId: string, delivery: string) => ({
      ...task('task-1', 'in_progress', T2),
      unansweredRejection: { verificationId, committedAt: T1, delivery },
    })
    try {
      updateUserPrefs({ language: 'en' })
      await refreshShellNotifications('manual')
      world.tasks = [rejected('vrf-a', 'AWAITING_DELIVERY')]
      await refreshShellNotifications('manual')
      expect(unreadNotificationCount.value).toBe(1)
      const first = shellNotifications.value[0]!
      expect(first.title).toBe('Task rejected · sangsu')
      expect(first.at).toBe(Date.parse(T1))
      world.tasks = [rejected('vrf-a', 'DELIVERED')]
      await refreshShellNotifications('manual')
      expect(unreadNotificationCount.value).toBe(1)
      // A failed read cannot establish a different submission.
      world.tasks = [rejected('　', 'DELIVERED')]
      await refreshShellNotifications('manual')
      expect(unreadNotificationCount.value).toBe(1)
      world.tasks = [rejected('vrf-b', 'DELIVERED')]
      await refreshShellNotifications('manual')
      expect(unreadNotificationCount.value).toBe(2)
      expect(new Set(shellNotifications.value.map(item => item.id)).size).toBe(2)
      await act(async () => { updateUserPrefs({ language: 'ko' }) })
      await refreshShellNotifications('manual')
      expect(shellNotifications.value).toHaveLength(2)
      const ui = render(h(NotificationsOverlayBody, {}), { container })
      const rows = ui.getAllByTestId('notification-item')
      expect(rows).toHaveLength(2)
      expect(rows[0]?.textContent).toContain('Task 반려')
      expect(rows[0]?.textContent).toContain('작업 task-1')
      fireEvent.click(rows[0]!)
      expect(currentRoute.value.path).toBe('/work/tasks/task-1')
      expect(unreadNotificationCount.value).toBe(1)
    } finally {
      await act(async () => { updateUserPrefs({ language: previous }) })
      dispose()
    }
  })

  it('shows the unread count on the pill, and the pill opens the panel', async () => {
    await act(async () => {
      render(h(TopBar, {}), { container })
    })
    const pill = () => container.querySelector('[data-testid="notifications-pill"]') as HTMLButtonElement
    expect(pill()).not.toBeNull()
    expect(pill().querySelector('[data-testid="notifications-badge"]')).toBeNull()
    expect(pill().getAttribute('aria-label')).toBe('알림 빠른 보기 (읽지 않음 0건)')

    await act(async () => {
      addShellNotifications([{ id: 'n1', kind: 'board', title: '새 글', body: 'b', at: 1, href: null }])
    })
    expect(pill().querySelector('[data-testid="notifications-badge"]')?.textContent).toBe('1')
    expect(pill().getAttribute('aria-label')).toBe('알림 빠른 보기 (읽지 않음 1건)')

    await act(async () => {
      pill().click()
    })
    expect(activeOverlay.value?.kind).toBe('notifications')
    await act(async () => {
      pill().click()
    })
    expect(activeOverlay.value).toBeNull()
  })

  it('reads the push devices for an Admin of this origin\'s own server only', async () => {
    const devicesReads = () => vi.mocked(fetch).mock.calls
      .filter(([input, init]) => parseGraphqlRequest(input, init)?.op === 'WebPushDeviceListQuery').length
    await act(async () => {
      render(h(NotificationsOverlayBody, {}), { container })
    })
    expect(devicesReads()).toBe(1)
    render(null, { container })
    workspaceTargets.value = [{ id: 'default', label: 'Default' }, { id: 'b', label: 'B', baseUrl: '/ws/b' }]
    activeWorkspaceId.value = 'b'
    await act(async () => {
      render(h(NotificationsOverlayBody, {}), { container })
    })
    expect(devicesReads()).toBe(1)
    expect(container.querySelector('[data-testid="push-devices"]')).toBeNull()
  })

  it('omits the Runtime filter for a worker opening an empty panel', () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    render(h(NotificationsOverlayBody, {}), { container })
    expect(container.querySelector('[data-testid="notifications-filter-runtime"]')).toBeNull()
    expect(container.querySelector('[data-testid="notifications-filter-board"]')).not.toBeNull()
  })

  it('checks this browser\'s push subscription once an Admin is signed in, also on a reload', async () => {
    const getRegistration = vi.fn(async () => undefined)
    Object.defineProperty(navigator, 'serviceWorker', { configurable: true, value: Object.assign(new EventTarget(), { getRegistration }) })
    authSession.value = { kind: 'probing' }
    const stop = installShellNotifications()
    try {
      expect(getRegistration).not.toHaveBeenCalled()
      // A reload: probing to signed in moves no epoch.
      authSession.value = makeSignedInSession()
      await vi.waitFor(() => expect(getRegistration).toHaveBeenCalledOnce())
      authSession.value = makeSignedInSession({ role: 'worker' })
      authSession.value = makeSignedInSession()
      await Promise.resolve()
      expect(getRegistration).toHaveBeenCalledOnce()
      bumpSessionEpoch()
      await vi.waitFor(() => expect(getRegistration).toHaveBeenCalledTimes(2))
    } finally {
      stop()
      Reflect.deleteProperty(navigator, 'serviceWorker')
    }
  })

  it('checks this browser\'s push subscription once the Admin is on this origin\'s own server', async () => {
    const getRegistration = vi.fn(async () => undefined)
    Object.defineProperty(navigator, 'serviceWorker', { configurable: true, value: Object.assign(new EventTarget(), { getRegistration }) })
    workspaceTargets.value = [{ id: 'default', label: 'Default' }, { id: 'b', label: 'B', baseUrl: '/ws/b' }]
    activeWorkspaceId.value = 'b'
    authSession.value = makeSignedInSession()
    const stop = installShellNotifications()
    try {
      await Promise.resolve()
      expect(getRegistration).not.toHaveBeenCalled()
      activeWorkspaceId.value = 'default'
      await vi.waitFor(() => expect(getRegistration).toHaveBeenCalledOnce())
    } finally {
      stop()
      Reflect.deleteProperty(navigator, 'serviceWorker')
    }
  })

  it('checks no push subscription for a session that is not an Admin', () => {
    const getRegistration = vi.fn(async () => undefined)
    Object.defineProperty(navigator, 'serviceWorker', { configurable: true, value: Object.assign(new EventTarget(), { getRegistration }) })
    authSession.value = makeSignedInSession({ role: 'worker' })
    const stop = installShellNotifications()
    stop()
    Reflect.deleteProperty(navigator, 'serviceWorker')
    expect(getRegistration).not.toHaveBeenCalled()
  })

  it('keeps history on refresh and removes only Runtime when the same account loses Admin', async () => {
    authSession.value = { kind: 'probing' }
    const stop = installShellNotifications()
    try {
      await act(async () => {
        // Initial sign-in on the default workspace does not advance the epoch.
        authSession.value = makeSignedInSession()
        addShellNotifications([
          { id: 'b', kind: 'board', title: '새 글', body: '', at: 1, href: null },
          { id: 't', kind: 'task', title: 'Task', body: '', at: 3, href: null },
          { id: 'r', kind: 'runtime', title: '모델 알림', body: '', at: 2, href: null },
        ])
        render(h('div', {}, h(TopBar, {}), h(NotificationsOverlayBody, {})), { container })
      })
      const badge = () => container.querySelector('[data-testid="notifications-badge"]')?.textContent
      const runtime = () => container.querySelector<HTMLButtonElement>('[data-testid="notifications-filter-runtime"]')
      await act(async () => {
        runtime()!.click()
        bumpSessionEpoch()
      })
      expect(badge()).toBe('3')
      expect(runtime()?.getAttribute('aria-pressed')).toBe('true')
      await act(async () => {
        authSession.value = makeSignedInSession({ role: 'worker' })
        bumpSessionEpoch()
      })
      expect(shellNotifications.value.map(item => item.id)).toEqual(['t', 'b'])
      expect(badge()).toBe('2')
      expect(runtime()).toBeNull()
      expect(container.querySelector('[data-testid="notifications-filter-all"]')?.getAttribute('aria-pressed')).toBe('true')
      expect(container.querySelector('[data-testid="notification-item"]')?.textContent).toContain('Task')
    } finally {
      stop()
    }
  })

  it('tells the next account nothing that already waited in its workspace', () => {
    const stop = installShellNotifications()
    const readAsks = (...askIds: string[]) => batch(() => {
      pendingAsks.value = askIds.map((askId) => makePendingAsk({ askId, askedAt: null }))
      hitlSourceStatus.value = { ...hitlSourceStatus.peek(), asks: { kind: 'ok' } }
    })
    try {
      readAsks()
      readAsks('ask-1')
      expect(shellNotifications.value).toHaveLength(1)
      batch(() => {
        authSession.value = makeSignedInSession({ accountId: 'acct-next' })
        bumpSessionEpoch()
      })
      expect(shellNotifications.value).toEqual([])
      readAsks('ask-2', 'ask-3')
      expect(shellNotifications.value).toEqual([])
      readAsks('ask-2', 'ask-3', 'ask-4')
      expect(shellNotifications.value.map((item) => item.href)).toEqual(['/work/inbox/ask-4?keeper=sangsu'])
    } finally {
      stop()
    }
  })

  it('does not reopen a page notification after leaving and returning to its workspace', () => {
    const shown = captureBrowserNotices()
    authSession.value = makeSignedInSession({ role: 'worker' })
    const stop = installShellNotifications()
    const initial = activeWorkspaceId.peek()
    try {
      pushPermission.value = 'granted'
      const row = { id: 't1', kind: 'task', title: 'Task', body: '검토', at: 1, href: '/work/tasks/task-1' } as const
      addShellNotifications([row])
      expect(showPushNotification(row)).toBe(true)
      batch(() => { activeWorkspaceId.value = 'elsewhere'; bumpSessionEpoch() })
      expect(shellNotifications.value).toEqual([])
      batch(() => { activeWorkspaceId.value = initial; bumpSessionEpoch() })
      addShellNotifications([row])
      const beforeClick = currentRoute.value.path
      expect(beforeClick).not.toBe(row.href)
      shown[0]!.onclick?.()
      expect(shown[0]!.close).toHaveBeenCalledOnce()
      expect(currentRoute.value.path).toBe(beforeClick)
      expect(unreadNotificationCount.value).toBe(1)

      // A new notification for that same event belongs to the current visit.
      expect(showPushNotification(row)).toBe(true)
      shown[1]!.onclick?.()
      expect(shown[1]!.close).toHaveBeenCalledOnce()
      expect(currentRoute.value.path).toBe(row.href)
      expect(unreadNotificationCount.value).toBe(0)
    } finally {
      stop()
      activeWorkspaceId.value = initial
    }
  })

  it('offers a browser click for a Task that arrived while the panel showed only Board', async () => {
    const notifications = captureBrowserNotices()
    authSession.value = { kind: 'probing' }
    const stop = installShellNotifications()
    try {
      authSession.value = makeSignedInSession({ role: 'worker' })
      pushPermission.value = 'granted'
      await refreshShellNotifications('manual', { feeds: ['tasks'] })
      activeOverlay.value = { kind: 'notifications' }
      const ui = render(h(NotificationsOverlayBody, {}), { container })
      fireEvent.click(ui.getByTestId('notifications-filter-board'))
      world.tasks = [task('task-1', 'done', T2)]
      await act(async () => { await refreshShellNotifications('manual', { feeds: ['tasks'] }) })
      expect(ui.queryByTestId('notification-item')).toBeNull()
      expect(unreadNotificationCount.value).toBe(1)
      expect(notifications).toHaveLength(1)
      await act(async () => { notifications[0]!.onclick?.() })
      expect(currentRoute.value.path).toBe('/work/tasks/task-1')
      expect(notifications[0]!.close).toHaveBeenCalled()
      expect(activeOverlay.value).toBeNull()
      expect(unreadNotificationCount.value).toBe(0)
    } finally {
      stop()
    }
  })

  it('only reads new rows that the active panel actually lists in a visible tab', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const stop = installShellNotifications()
    const arrive = async (id: string, kind: 'task' | 'board' | 'approval') => {
      await act(async () => {
        addShellNotifications([{ id, kind, title: id, body: 'details', at: Date.parse(T1), href: null }])
      })
    }
    try {
      setDocumentHidden(false)
      activeOverlay.value = { kind: 'notifications' }
      await arrive('before-mount', 'board')
      const ui = render(h(NotificationsOverlayBody, {}), { container })
      fireEvent.click(ui.getByTestId('notifications-filter-board'))
      await arrive('visible', 'board')
      await arrive('filtered-task', 'task')
      await arrive('filtered-wait', 'approval')
      expect(ui.getAllByTestId('notification-item')).toHaveLength(2)
      expect(unreadNotificationCount.value).toBe(3)
      setDocumentHidden(true)
      await arrive('hidden', 'board')
      setDocumentHidden(false)
      fireEvent.click(ui.getByTestId('notifications-filter-task'))
      expect(ui.getByTestId('notification-item').getAttribute('data-read')).toBe('false')
      await arrive('visible-task', 'task')
      ui.rerender(h('div', {}))
      await arrive('after-unmount', 'task')
      const seen = shellNotifications.value.filter(row => row.read).map(row => row.id).sort()
      expect(seen).toEqual(['visible', 'visible-task'])
      expect(unreadNotificationCount.value).toBe(5)
    } finally {
      setDocumentHidden(false)
      activeOverlay.value = null
      stop()
    }
  })

  it('lists rows in the panel, filters by kind, and a click opens where it happened', async () => {
    await act(async () => {
      render(h('div', {}, h(TopBar, {}), h(NotificationsOverlayBody, {})), { container })
    })
    expect(container.querySelector('[data-testid="notifications-empty"]')?.textContent)
      .toContain('도착한 알림이 없습니다')

    await act(async () => {
      addShellNotifications([
        { id: 't1', kind: 'task', title: 'Task 승인 · sangsu', body: '[task-1] 작업', at: 20, href: '/work/tasks/task-1' },
        { id: 'b1', kind: 'board', title: '새 글 · code-reviewer', body: '글', at: 10, href: '/knowledge/board/p-1' },
      ])
    })
    const rows = () => [...container.querySelectorAll('[data-testid="notification-item"]')]
    expect(rows().map((row) => row.getAttribute('data-kind'))).toEqual(['task', 'board'])
    expect(rows().every((row) => row.getAttribute('data-read') === 'false')).toBe(true)

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="notifications-filter-board"]') as HTMLButtonElement)
    })
    expect(rows().map((row) => row.getAttribute('data-kind'))).toEqual(['board'])

    await act(async () => {
      (rows()[0] as HTMLElement).click()
    })
    expect(currentRoute.value.path).toBe('/knowledge/board/p-1')
    expect(unreadNotificationCount.value).toBe(1)

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="notifications-mark-all-read"]') as HTMLButtonElement)
    })
    expect(unreadNotificationCount.value).toBe(0)
  })

  it('shares only a saved language with the worker, including changes and removal in another tab', async () => {
    const previous = userPrefs.peek()
    const dispose = initUserPrefs()
    const stored = new Map<string, string>()
    const cache = {
      match: async (key: string) => stored.has(key) ? new Response(stored.get(key)) : undefined,
      put: async (key: string, value: Response) => { stored.set(key, await value.text()) },
      delete: async (key: string) => stored.delete(key),
    }
    vi.stubGlobal('caches', { open: async () => cache, match: cache.match })
    updateUserPrefs({ language: 'en', inputDeviceId: 'microphone-in-this-browser' })
    const stop = installShellNotifications()
    const storage = window.localStorage
    const getItem = vi.fn((key: string) => storage.getItem(key))
    const setItem = vi.fn((key: string, value: string) => storage.setItem(key, value))
    const access = vi.spyOn(window, 'localStorage', 'get').mockReturnValue({
      getItem, setItem,
      removeItem: (key: string) => storage.removeItem(key),
      key: (index: number) => storage.key(index),
      clear: () => storage.clear(),
      get length() { return storage.length },
    })
    try {
      await vi.waitFor(() => expect([...stored.values()]).toEqual(['en']))
      updateUserPrefs({ language: 'ko' })
      await vi.waitFor(() => expect([...stored.values()]).toEqual(['ko']))
      await expect(pushLanguage()).resolves.toBe('ko')
      setItem.mockClear().mockImplementation((key, value) => {
        if (key === USER_PREFS_STORAGE_KEY) throw new DOMException('write denied', 'SecurityError')
        storage.setItem(key, value)
      })
      await act(async () => { updateUserPrefs({ language: 'en' }) })
      expect(setItem).toHaveBeenCalledWith(USER_PREFS_STORAGE_KEY, expect.any(String))
      expect(userPrefsSaved.peek()).toBe(false)
      expect(userPrefs.peek().language).toBe('en')
      expect(savedUiLanguage()).toBe('ko')
      await expect(pushLanguage()).resolves.toBe('ko')
      setItem.mockImplementation((key, value) => storage.setItem(key, value))
      storage.setItem(USER_PREFS_STORAGE_KEY, JSON.stringify({ language: 'en' }))
      window.dispatchEvent(new StorageEvent('storage', { key: USER_PREFS_STORAGE_KEY }))
      await vi.waitFor(() => expect([...stored.values()]).toEqual(['en']))
      getItem.mockImplementation(key => {
        if (key === USER_PREFS_STORAGE_KEY) throw new DOMException('read denied', 'SecurityError')
        return storage.getItem(key)
      })
      await sharePushLanguage(savedUiLanguage)
      expect(stored.size).toBe(0)
      getItem.mockImplementation(key => storage.getItem(key))
      expect(savedUiLanguage()).toBe('en')
      await sharePushLanguage(savedUiLanguage)
      expect([...stored.values()]).toEqual(['en'])
      window.localStorage.removeItem(USER_PREFS_STORAGE_KEY)
      window.dispatchEvent(new StorageEvent('storage', { key: USER_PREFS_STORAGE_KEY }))
      await vi.waitFor(() => expect(stored.size).toBe(0))
    } finally {
      access.mockRestore()
      stop()
      updateUserPrefs(previous)
      dispose()
    }
  })

  it('keeps the latest saved language if a different tab writes during a slow put without locks', async () => {
    let saved: UiLang = 'ko'
    let cached: string | null = null
    const cache = {
      match: async () => undefined,
      put: async (_key: string, response: Response) => {
        const language = await response.text()
        saved = 'en'
        cached = language
      },
    }
    vi.stubGlobal('navigator', {})
    vi.stubGlobal('caches', { open: async () => cache })
    await sharePushLanguage(() => saved)
    expect(cached).toBe('en')
  })

  it('keeps the active filter and read state when switching languages in the panel', async () => {
    const previous = userPrefs.peek().language
    const dispose = initUserPrefs()
    authSession.value = makeSignedInSession({ role: 'worker' })
    pushPermission.value = 'denied'
    try {
      updateUserPrefs({ language: 'en' })
      addShellNotifications([
        { id: 'decision', kind: 'approval', title: { ko: '도구 승인', en: 'Tool approval' },
          body: '예산표.csv', at: 20, href: '/work/inbox/a?source=tool_approval' },
        { id: 'question', kind: 'ask', title: 'Question', body: '건너뛸까요?', at: 10, href: '/work/inbox/q' },
      ])
      const ui = render(h(NotificationsOverlayBody, {}), { container })
      expect(ui.getByRole('group', { name: 'Notification types' })).toBeTruthy()
      expect(ui.queryByRole('button', { name: /Runtime/ })).toBeNull()
      expect(ui.getByTestId('notifications-push-state').textContent).toContain('blocked')
      fireEvent.click(ui.getByRole('button', { name: /Approvals/, pressed: false }))
      expect(ui.getAllByTestId('notification-item')).toHaveLength(1)
      expect(ui.getByTestId('notification-item').getAttribute('aria-label')).toContain('unread')
      fireEvent.click(ui.getByRole('button', { name: 'Mark all as read' }))
      expect(unreadNotificationCount.value).toBe(0)
      await act(async () => { updateUserPrefs({ language: 'ko' }) })
      expect(ui.getByTestId('notifications-filter-approval').getAttribute('aria-pressed')).toBe('true')
      const row = ui.getByTestId('notification-item')
      expect(row.getAttribute('data-read')).toBe('true')
      expect(row.getAttribute('aria-label')).toContain('도구 승인')
      expect(row.textContent).toContain('예산표.csv')
      fireEvent.click(row)
      expect(currentRoute.value.path).toBe('/work/inbox/a')
      expect(unreadNotificationCount.value).toBe(0)
    } finally {
      await act(async () => { updateUserPrefs({ language: previous }) })
      dispose()
    }
  })

  it('keeps the badge and the panel when the browser denied push', async () => {
    pushPermission.value = 'denied'
    await act(async () => {
      render(h(NotificationsOverlayBody, {}), { container })
    })
    expect(container.querySelector('[data-testid="notifications-push-state"]')?.textContent)
      .toContain('브라우저 알림이 차단되어 있습니다')
    expect(container.querySelector('[data-testid="notifications-enable-push"]')).toBeNull()
  })

  it('requests Query.boardPosts, Query.tasks, Query.keeperAsks, and Query.scheduledAutomation via GraphQL for shell notification diffs', async () => {
    const requested: string[] = []
    const operations: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requested.push(url)
      const gql = parseGraphqlRequest(input, init)
      if (gql) operations.push(gql.op)
      if (gql?.op === 'FeedBoardPostsQuery') return json({ data: { boardPosts: { edges: world.posts.map((node) => ({ node })), unreadableSources: [] } } })
      if (gql?.op === 'FeedTasksQuery') {
        return json({ data: { tasks: { __typename: 'TasksSnapshot', currentTasks: world.tasks } } })
      }
      if (gql?.op === 'KeeperAsksOpenQuery') {
        return json({
          data: gqlKeeperAsksListData(
            (world.asks as readonly Record<string, unknown>[]).map(gqlKeeperAskFromRest),
          ),
        })
      }
      if (gql?.op === 'ScheduledAutomationPageQuery') {
        const reqs = (world.schedules as readonly Record<string, unknown>[]).map(gqlScheduleRequestFromRest)
        return json({ data: gqlScheduledAutomationPageData(reqs) })
      }
      return json({})
    }))

    await refreshShellNotifications('manual')
    expect(operations).toContain('FeedBoardPostsQuery')
    expect(operations).toContain('FeedTasksQuery')
    expect(operations).toContain('KeeperAsksOpenQuery')
    expect(operations).toContain('ScheduledAutomationPageQuery')
    expect(requested.some((u) => u.includes('/api/v1/keepers/asks'))).toBe(false)
    expect(requested.some((u) => u.includes('/api/v1/dashboard/scheduled-automation'))).toBe(false)
  })

  it('tells a post written while comments cannot be read, and nothing that was only missing meanwhile', async () => {
    let unreadableSources: readonly string[] = []
    const answer = fetch
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (parseGraphqlRequest(input, init)?.op !== 'FeedBoardPostsQuery') return answer(input, init)
      return json({ data: { boardPosts: { edges: world.posts.map((node) => ({ node })), unreadableSources } } })
    }))
    const whole = [{ ...post('p-1', T0), replyCount: 3 }, post('p-2', T0)]
    world.posts = whole
    await refreshShellNotifications('manual')

    world.posts = [post('p-1', T0)]
    unreadableSources = ['POSTS', 'COMMENTS']
    await refreshShellNotifications('manual')
    world.posts = whole
    unreadableSources = []
    await refreshShellNotifications('manual')
    expect(shellNotifications.value).toEqual([])

    world.posts = [post('p-3', T1), post('p-1', T0), post('p-2', T0)]
    unreadableSources = ['COMMENTS']
    await refreshShellNotifications('manual')
    expect(shellNotifications.value.map((item) => item.id)).toEqual(['board:post:p-3'])
    world.posts = [post('p-3', T1), ...whole]
    unreadableSources = []
    await refreshShellNotifications('manual')
    expect(shellNotifications.value.map((item) => item.id)).toEqual(['board:post:p-3'])
  })

  it('keeps prior task snapshot without bogus notifications when Query.tasks returns TasksBacklogUnavailable', async () => {
    world.tasks = [task('t-gap', 'awaiting_verification', T0)]
    let tasksUnavailable = false
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'FeedBoardPostsQuery') return json({ data: { boardPosts: { edges: world.posts.map((node) => ({ node })), unreadableSources: [] } } })
      if (gql?.op === 'FeedTasksQuery') {
        return json({
          data: {
            tasks: tasksUnavailable
              ? { __typename: 'TasksBacklogUnavailable', detail: 'backlog unreadable' }
              : { __typename: 'TasksSnapshot', currentTasks: world.tasks },
          },
        })
      }
      if (gql?.op === 'KeeperAsksOpenQuery') {
        return json({
          data: gqlKeeperAsksListData(
            (world.asks as readonly Record<string, unknown>[]).map(gqlKeeperAskFromRest),
          ),
        })
      }
      if (gql?.op === 'ScheduledAutomationPageQuery') {
        const reqs = (world.schedules as readonly Record<string, unknown>[]).map(gqlScheduleRequestFromRest)
        return json({ data: gqlScheduledAutomationPageData(reqs) })
      }
      return json({})
    }))

    await refreshShellNotifications('manual')
    expect(shellNotifications.value).toHaveLength(0)

    tasksUnavailable = true
    await refreshShellNotifications('manual')
    expect(shellNotifications.value).toHaveLength(0)

    tasksUnavailable = false
    world.tasks = [task('t-gap', 'done', T1)]
    await refreshShellNotifications('manual')
    expect(shellNotifications.value.map((n) => n.kind)).toEqual(['task'])
  })
})
