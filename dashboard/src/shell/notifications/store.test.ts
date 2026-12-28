// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { activeWorkspaceId, authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { activeOverlay } from '../shell-state'
import { formatNotificationBadge } from './model'
import {
  listenForWorkerOpens,
  pushPermission,
  requestPushPermission,
  setPushOpener,
  showPushNotification,
} from './push'
import {
  MAX_SHELL_NOTIFICATIONS,
  addShellNotifications,
  clearShellNotifications,
  markAllShellNotificationsRead,
  markShellNotificationRead,
  observeNotificationPanel,
  shellNotifications,
  unreadNotificationCount,
} from './store'

const seed = (id: string, at = 1_000, over: Partial<Parameters<typeof addShellNotifications>[0][number]> = {}) => ({
  id,
  kind: 'board' as const,
  title: `제목 ${id}`,
  body: '본문',
  at,
  href: null,
  ...over,
})

describe('shell notification store', () => {
  afterEach(() => {
    clearShellNotifications()
  })

  it('adds an event once, newest first, and counts what is unread', () => {
    expect(addShellNotifications([seed('a', 1_000), seed('b', 3_000), seed('c', 2_000)])).toHaveLength(3)
    expect(shellNotifications.value.map((item) => item.id)).toEqual(['b', 'c', 'a'])
    expect(addShellNotifications([seed('b', 3_000)])).toEqual([])
    expect(shellNotifications.value).toHaveLength(3)
    expect(unreadNotificationCount.value).toBe(3)
  })

  it('marks one row, then the rest', () => {
    addShellNotifications([seed('a', 2_000), seed('b', 1_000)])
    markShellNotificationRead('a')
    expect(unreadNotificationCount.value).toBe(1)
    markShellNotificationRead('a')
    expect(unreadNotificationCount.value).toBe(1)
    markAllShellNotificationsRead()
    expect(unreadNotificationCount.value).toBe(0)
    expect(shellNotifications.value.every((item) => item.read)).toBe(true)
  })

  it('tells how many rows a badge may claim', () => {
    expect(formatNotificationBadge(0)).toBe('0')
    expect(formatNotificationBadge(7)).toBe('7')
    expect(formatNotificationBadge(100)).toBe('99+')
  })

  it('keeps at most the cap, dropping the oldest', () => {
    const many = Array.from({ length: MAX_SHELL_NOTIFICATIONS + 10 }, (_, index) => seed(`n${index}`, index))
    addShellNotifications(many)
    expect(shellNotifications.value).toHaveLength(MAX_SHELL_NOTIFICATIONS)
    // The ten oldest are the ones that went.
    expect(shellNotifications.value.at(-1)?.id).toBe('n10')
  })

  it('still offers earlier events for delivery when the open list has no room for them', () => {
    const leave = observeNotificationPanel(() => true)
    try {
      const batch = Array.from({ length: MAX_SHELL_NOTIFICATIONS + 1 }, (_, i) => seed(`in-${i}`, i + 1))
      const arriving = addShellNotifications(batch)
      expect(arriving.filter(row => !row.read).map(row => row.id)).toEqual(['in-0'])
      const late = addShellNotifications([seed('earlier', 0)])
      expect(late[0]).toMatchObject({ id: 'earlier', read: false })
      expect(shellNotifications.value.some(row => row.id === 'earlier')).toBe(false)
      expect(shellNotifications.value.every(row => row.read)).toBe(true)
    } finally {
      leave()
    }
  })

  it('reads at once what arrives while the panel is on screen, and only that', () => {
    const leave = observeNotificationPanel(() => activeOverlay.peek()?.kind === 'notifications')
    addShellNotifications([seed('closed', 1_000)])
    activeOverlay.value = { kind: 'notifications' }
    addShellNotifications([seed('open', 2_000)])
    activeOverlay.value = null
    leave()
    addShellNotifications([seed('after', 3_000)])
    expect(shellNotifications.value.map((item) => [item.id, item.read])).toEqual([
      ['after', false],
      ['open', true],
      ['closed', false],
    ])
  })
})

describe('shell notification push', () => {
  beforeEach(() => {
    authSession.value = makeSignedInSession()
  })

  afterEach(() => {
    clearShellNotifications()
    resetAuthStateForTests()
    vi.unstubAllGlobals()
    pushPermission.value = 'unsupported'
    setPushOpener(() => {})
  })

  /** A stand-in with the page's `Notification` surface: a constructor, `permission`, `requestPermission`. */
  function stubNotification(permission: NotificationPermission, answer: NotificationPermission = permission) {
    class FakeNotification {
      static permission = permission
      static requestPermission = vi.fn(async () => answer)
      static readonly instances: FakeNotification[] = []
      readonly title: string
      readonly options: NotificationOptions
      onclick: null | (() => void) = null
      readonly close = vi.fn()
      constructor(title: string, options: NotificationOptions) {
        this.title = title
        this.options = options
        FakeNotification.instances.push(this)
      }
    }
    vi.stubGlobal('Notification', FakeNotification)
    return FakeNotification
  }

  const item = { id: 'board:post:p-1', kind: 'board', title: '새 글', body: '본문', href: '/knowledge/board/p-1' } as const

  it('shows nothing without permission granted', () => {
    stubNotification('default')
    pushPermission.value = 'default'
    expect(showPushNotification(item)).toBe(false)
    stubNotification('denied')
    pushPermission.value = 'denied'
    expect(showPushNotification(item)).toBe(false)
    pushPermission.value = 'unsupported'
    expect(showPushNotification(item)).toBe(false)
  })

  it('shows one push per event when granted, and a click opens where it happened', () => {
    const Fake = stubNotification('granted')
    pushPermission.value = 'granted'
    const open = vi.fn()
    setPushOpener(open)
    expect(showPushNotification(item)).toBe(true)
    expect(Fake.instances.map((shown) => [shown.title, shown.options])).toEqual([[
      '새 글',
      // One tag per event: a re-observation replaces instead of stacking.
      { body: '본문', tag: 'masc.shell.notification:board:post:p-1' },
    ]])
    expect(open).not.toHaveBeenCalled()
    Fake.instances[0]!.onclick?.()
    expect(open).toHaveBeenCalledWith('/knowledge/board/p-1')
    expect(Fake.instances[0]!.close).toHaveBeenCalled()
  })

  it('reads just the clicked event when two notifications open the same Task', () => {
    const Fake = stubNotification('granted')
    pushPermission.value = 'granted'
    const open = vi.fn()
    setPushOpener(open)
    const task = { kind: 'task', href: '/work/tasks/t1' } as const
    const fresh = addShellNotifications([seed('first', 1, task), seed('second', 2, task)])
    for (const row of fresh) expect(showPushNotification(row)).toBe(true)
    bumpSessionEpoch()
    Fake.instances[0]!.onclick?.()
    expect(open).toHaveBeenCalledWith(task.href)
    expect(shellNotifications.value.map(row => [row.id, row.read])).toEqual([['second', false], ['first', true]])
    expect(unreadNotificationCount.value).toBe(1)
  })

  it.each(['account', 'workspace', 'role'])('ignores an old click after a change of %s', change => {
    const Fake = stubNotification('granted')
    pushPermission.value = 'granted'
    const open = vi.fn()
    setPushOpener(open)
    const old = { ...item, id: 'runtime:previous', kind: 'runtime', href: '/models' } as const
    expect(showPushNotification(old)).toBe(true)
    if (change === 'account') authSession.value = makeSignedInSession({ accountId: 'other' })
    if (change === 'workspace') activeWorkspaceId.value = 'another-workspace'
    if (change === 'role') authSession.value = makeSignedInSession({ role: 'worker' })
    bumpSessionEpoch()
    addShellNotifications([{ ...old, at: 10 }])
    Fake.instances[0]!.onclick?.()
    expect(Fake.instances[0]!.close).toHaveBeenCalled()
    expect(open).not.toHaveBeenCalled()
    expect(unreadNotificationCount.value).toBe(1)
  })

  it('asks only when asked to, and reports what the browser decided', async () => {
    const Fake = stubNotification('default', 'granted')
    pushPermission.value = 'default'
    await requestPushPermission()
    expect(Fake.requestPermission).toHaveBeenCalledTimes(1)
    expect(pushPermission.value).toBe('granted')
  })

  it('survives a constructor that throws', () => {
    class Refusing {
      static permission = 'granted' as NotificationPermission
      static requestPermission = vi.fn(async () => 'granted' as const)
      constructor() { throw new Error('blocked by policy') }
      close(): void {}
    }
    vi.stubGlobal('Notification', Refusing)
    pushPermission.value = 'granted'
    expect(showPushNotification(item)).toBe(false)
  })
})

describe('a notice clicked in the dashboard worker', () => {
  afterEach(() => {
    Reflect.deleteProperty(navigator, 'serviceWorker')
    setPushOpener(() => {})
  })

  it('opens the item the worker names, and nothing else', () => {
    const container = new EventTarget()
    Object.defineProperty(navigator, 'serviceWorker', { configurable: true, value: container })
    const open = vi.fn()
    setPushOpener(open)
    const stop = listenForWorkerOpens()
    const post = (data: unknown) => container.dispatchEvent(new MessageEvent('message', { data }))
    post({ kind: 'open-wait', path: '/work/inbox/ask-1' })
    post({ kind: 'open-wait', path: 'https://elsewhere.example/' })
    post({ path: '/work/inbox/ask-2' })
    expect(open.mock.calls).toEqual([['/work/inbox/ask-1']])
    stop()
    post({ kind: 'open-wait', path: '/work/inbox/ask-3' })
    expect(open).toHaveBeenCalledOnce()
  })
})
