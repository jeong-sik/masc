// @vitest-environment happy-dom
import { batch } from '@preact/signals-react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  hitlSourceStatus,
  pendingApprovals,
  pendingAsks,
  pendingGateApprovals,
  pendingGoalConfirmations,
  resetShellStateForTests,
  type HitlSourceKey,
  type HitlSourceState,
  type PendingApprovalItem,
  type PendingAskItem,
  type PendingGateItem,
  type PendingGoalConfirmItem,
} from '../shell-state'
import type { ShellNotification } from './model'
import { pushPermission, setPushOpener } from './push'
import { shellNotifications } from './store'
import { watchWaitingNotifications, type WaitingNotifications } from './waiting'

const WORKSPACE = 'ws-1'
const ASKED_AT = 1_797_000_000

function ask(askId: string): PendingAskItem {
  return { askId, keeper: 'sangsu', prompt: '이대로 갈까요?', questionCount: 1, askedAt: ASKED_AT, workspaceId: WORKSPACE, revision: 'a-1' }
}

function approval(approvalId: string): PendingApprovalItem {
  return {
    approvalId, keeper: 'sangsu', toolCallId: `call-${approvalId}`, tool: 'tool_execute',
    args: '{"token":"secret-in-args"}', question: 'run with secret-in-question', because: '',
    askedAt: ASKED_AT, timeoutSec: 600, workspaceId: WORKSPACE, revision: `${approvalId}:${ASKED_AT}`,
  }
}

function gate(id: string, phase: string, waitsForPerson = true): PendingGateItem {
  return { id, keeper: 'sangsu', toolName: 'jira_write', phase, waitsForPerson, waitingSec: 3, requestedAt: ASKED_AT, workspaceId: WORKSPACE }
}

function goal(goalId: string, updatedAt: string): PendingGoalConfirmItem {
  return { goalId, title: '알림을 제대로', updatedAt, workspaceId: WORKSPACE }
}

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
const readGoals = (...rows: PendingGoalConfirmItem[]) => read('planning', () => { pendingGoalConfirmations.value = rows })

/** What a notification is about, without the number that tells two waits of one item apart. */
const about = (item: ShellNotification) => item.id.split('#')[0]
const ids = () => shellNotifications.value.map(about).sort()
const unread = () => shellNotifications.value.filter((item) => !item.read).map(about)

describe('what began to wait for a person', () => {
  let waiting: WaitingNotifications

  beforeEach(() => {
    resetShellStateForTests()
    waiting = watchWaitingNotifications()
  })

  afterEach(() => {
    waiting.stop()
    vi.unstubAllGlobals()
    pushPermission.value = 'unsupported'
    setPushOpener(() => {})
    resetShellStateForTests()
  })

  it('tells nothing that was waiting already, then each new item once with a link to it', () => {
    readAsks(ask('ask-1'))
    readApprovals(approval('ap-1'))
    readGate(gate('gate-1', 'queued'))
    readGoals(goal('goal-1', '2026-12-17T10:00:00Z'))
    expect(ids()).toEqual([])

    readAsks(ask('ask-1'), ask('ask-2'))
    readApprovals(approval('ap-1'), approval('ap-2'))
    readGate(gate('gate-1', 'queued'), gate('gate-2', 'queued'))
    readGoals(goal('goal-1', '2026-12-17T10:00:00Z'), goal('goal-2', '2026-12-17T11:00:00Z'))
    const links = () => Object.fromEntries(shellNotifications.value.map((item) => [item.href, [item.kind, item.at]]))
    const told = {
      '/work/inbox/ask-2': ['ask', ASKED_AT * 1000],
      '/work/inbox/ap-2?source=tool_approval': ['approval', ASKED_AT * 1000],
      '/work/inbox/gate-2?source=channel_gate': ['approval', ASKED_AT * 1000],
      '/work/inbox/goal-2?source=goal_confirmation': ['approval', Date.parse('2026-12-17T11:00:00Z')],
    }
    expect(links()).toEqual(told)

    readAsks(ask('ask-1'), ask('ask-2'))
    expect(links()).toEqual(told)
  })

  it('keeps what a held call would send out of the notification', () => {
    readApprovals()
    readApprovals(approval('ap-1'))
    const [told] = shellNotifications.value
    expect(`${told!.title} ${told!.body}`).toContain('tool_execute')
    expect(`${told!.title} ${told!.body}`).not.toContain('secret')
  })

  it('shows a browser notification whose click opens the item', () => {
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
    expect(shown.map((item) => item.title)).toEqual(['도구 승인 요청 · sangsu'])
    // Another tab has seen other waits. The tag must not depend on them, or each tab shows its own.
    expect(shown[0]!.options.tag).toBe(`masc.shell.notification:approval:tool:ap-1:${ASKED_AT}#1`)
    shown[0]!.onclick?.()
    expect(open).toHaveBeenCalledWith('/work/inbox/ap-1?source=tool_approval')
  })

  it('marks an item read when it no longer waits', () => {
    readAsks()
    readAsks(ask('ask-1'), ask('ask-2'))
    expect(unread()).toHaveLength(2)
    readAsks(ask('ask-2'))
    expect(ids()).toHaveLength(2)
    expect(unread()).toEqual(['ask:waiting:ask-2'])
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

  it('tells a Goal once per wait, not per edit while it waits', () => {
    readGoals()
    readGoals(goal('goal-1', '2026-12-17T10:00:00Z'))
    readGoals(goal('goal-1', '2026-12-17T10:30:00Z'))
    expect(ids()).toHaveLength(1)
    readGoals()
    expect(unread()).toEqual([])
    readGoals(goal('goal-1', '2026-12-17T12:00:00Z'))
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
    expect(ids()).toEqual(['ask:waiting:ask-2'])
  })

  it('primes again after a reset', () => {
    readAsks()
    waiting.reset()
    readAsks(ask('ask-1'))
    expect(ids()).toEqual([])
    readAsks(ask('ask-1'), ask('ask-2'))
    expect(ids()).toEqual(['ask:waiting:ask-2'])
  })
})
