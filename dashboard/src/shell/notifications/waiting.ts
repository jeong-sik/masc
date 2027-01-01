/**
 * Tells what began to wait for a person: a Keeper's question, a tool call or a
 * Gate request held for approval, a Goal whose completion needs a confirmation.
 *
 * It compares the lists the shell already reads for the top strip and the Inbox
 * count, so it sends no request of its own and is as fresh as they are. What
 * was waiting when the page opened is on that strip already: the first read of
 * a list only primes it.
 */

import { askTarget } from '../../api/keeper-ask-target'
import { effect } from '@preact/signals-react'
import { addonAsks, addonAskKey } from '../../workspaces/runtime/addon-asks-read'
import { authSession, canManageWorkspaceContent } from '../../core/auth'
import type { LaneAddonAskRow } from '../../workspaces/runtime/types'
import { decodeApprovalQueuePhase } from '../../lib/gate-approval-labels'
import { readInstantMs } from '../../lib/format-time'
import { randomUuid } from '../../lib/uuid'
import { inboxItemPath } from '../../routes/paths'
import type { AwaitingGoal } from '../../workspaces/work/inbox-goals'
import {
  hitlSourceStatus,
  pendingApprovals,
  pendingAsks,
  pendingGateApprovals,
  pendingGoalConfirmations,
  type HitlSourceKey,
  type PendingApprovalItem,
  type PendingAskItem,
  type PendingGateItem,
} from '../shell-state'
import { clipNotificationText, type ShellNotificationSeed } from './model'
import { closeEndedWaitNotifications, showWaitNotification } from './push'
import { addShellNotifications, clearWaitNotifications, markShellNotificationRead } from './store'
import { GOAL_TITLE, gateApprovalCopy, installationBody, questionTitle, toolApprovalCopy } from './wait-copy'

/** The lists whose rows the Inbox asks a person to answer. Passing one as a
 *  `WaitSource` checks that the server's pushes use the same names. */
type WaitingSource = Exclude<HitlSourceKey, 'verification'>

interface WaitingItem {
  /** Names one wait for as long as it lasts. */
  readonly key: string
  /** The Inbox item: a Gate row keeps it while its phase changes. */
  readonly path: string
  /** Older pushes linked a question without its Keeper. */
  readonly previousPath?: string
  readonly seed: ShellNotificationSeed
  /** The server pushes it; a row that cannot say counts as not. */
  readonly pushed: boolean
}

function waitingItem(
  key: string,
  seed: Omit<ShellNotificationSeed, 'href'>,
  path: string,
  pushedToOperator: boolean | null,
  previousPath?: string,
): WaitingItem {
  return { key, path, ...(previousPath && { previousPath }), seed: { ...seed, href: path }, pushed: pushedToOperator === true }
}

const MS_PER_SECOND = 1000

function askedAtMs(seconds: number | null, observedAt: number): number {
  return seconds === null ? observedAt : seconds * MS_PER_SECOND
}

function askWaiting(ask: PendingAskItem, observedAt: number): WaitingItem {
  const key = askTarget(ask)
  return waitingItem(key, {
    id: `ask:waiting:${key}`,
    kind: 'ask',
    title: questionTitle(ask.keeper),
    body: clipNotificationText(ask.prompt),
    at: askedAtMs(ask.askedAt, observedAt),
  }, inboxItemPath('keeper_ask', ask.askId, ask.keeper), ask.pushedToOperator,
    inboxItemPath('keeper_ask', ask.askId))
}

function installationWaiting(ask: LaneAddonAskRow): WaitingItem {
  const key = addonAskKey(ask)
  const count = ask.questions.length
  return waitingItem(key, {
    id: `ask:addon:${key}`,
    kind: 'ask',
    title: ask.title,
    body: installationBody(count),
    at: ask.asked_at * MS_PER_SECOND,
  }, inboxItemPath('addon_ask', key), true)
}

function toolApprovalWaiting(approval: PendingApprovalItem, observedAt: number): WaitingItem {
  return waitingItem(approval.revision, {
    id: `approval:tool:${approval.revision}`,
    kind: 'approval',
    ...toolApprovalCopy(approval.keeper, approval.tool || approval.toolCallId),
    at: askedAtMs(approval.askedAt, observedAt),
  }, inboxItemPath('tool_approval', approval.approvalId), approval.pushedToOperator)
}

/**
 * The server says which rows wait for a person; the others wait for the Auto
 * Judge. The phase is part of the wait, so a row told while queued is told
 * again when the Auto Judge stops on it.
 */
function gateWaiting(gate: PendingGateItem, observedAt: number): WaitingItem | null {
  const phase = decodeApprovalQueuePhase(gate.phase)
  if (!gate.waitsForPerson || phase === 'judging') return null
  const key = `${gate.id}:${gate.phase}`
  return waitingItem(key, {
    id: `approval:gate:${key}`,
    kind: 'approval',
    ...gateApprovalCopy(gate.keeper, gate.toolName, phase),
    // `requestedAt` is when the row was queued, not when a later phase began.
    at: phase === 'queued' ? askedAtMs(gate.requestedAt, observedAt) : observedAt,
  }, inboxItemPath('channel_gate', gate.id), gate.pushedToOperator)
}

function goalWaiting(goal: AwaitingGoal, observedAt: number): WaitingItem {
  return waitingItem(goal.goalId, {
    id: `approval:goal:${goal.goalId}`,
    kind: 'approval',
    title: GOAL_TITLE,
    body: clipNotificationText(goal.title),
    at: readInstantMs(goal.updatedAt) ?? observedAt,
  }, inboxItemPath('goal_confirmation', goal.goalId), goal.pushedToOperator ?? null)
}

export interface WaitingNotifications {
  /** Forgets what was seen: the next read of each list primes it again. */
  readonly reset: () => void
  readonly stop: () => void
}

export function watchWaitingNotifications(): WaitingNotifications {
  /** Per list, each wait last seen and the id of its notification. */
  const seen = new Map<WaitingSource, ReadonlyMap<string, string>>()
  /** Per list, the Inbox items that wait now. */
  const waitingPaths = new Map<WaitingSource, ReadonlySet<string>>()
  /** Moves on at each reset, so a close or a show still waiting on the
   *  browser does not act for the account or workspace before. */
  let generation = 0

  const compare = (source: WaitingSource, items: readonly WaitingItem[]): void => {
    const before = seen.get(source)
    const now = new Map<string, string>()
    const arrived: ShellNotificationSeed[] = []
    const newlyWaiting = new Map<string, WaitingItem>()
    for (const wait of items) {
      const { key, seed } = wait
      if (now.has(key)) continue
      const known = before?.get(key)
      if (before === undefined || known !== undefined) {
        // Priming a list creates no display. A repeated read keeps its original occurrence.
        now.set(key, known ?? seed.id)
        continue
      }
      // Only the opaque display ID goes to the browser. A retry at the same
      // address or a second tab must not acknowledge this tab's new row.
      const pageNoticeId = randomUuid()
      const id = `${seed.id}#${pageNoticeId}`
      now.set(key, id)
      newlyWaiting.set(id, wait)
      arrived.push({ ...seed, id, wait: { source, pageNoticeId } })
    }
    seen.set(source, now)
    const waitedBefore = waitingPaths.get(source)
    // A notice from an older server can be closed only after the last
    // possible question it refers to leaves the visible queue.
    const waitingNow = new Set(items.flatMap(item => item.previousPath ? [item.path, item.previousPath] : [item.path]))
    waitingPaths.set(source, waitingNow)
    const current = generation
    // After the first read only a wait this page saw end is closed: a push
    // that landed while the list was being read is not in it yet.
    const endedPaths = waitedBefore === undefined
      ? null
      : new Set([...waitedBefore].filter((path) => !waitingNow.has(path)))
    if (endedPaths === null || endedPaths.size > 0) {
      void closeEndedWaitNotifications(source, (path) =>
        current === generation && !waitingPaths.get(source)?.has(path) && (endedPaths === null || endedPaths.has(path)))
    }
    const ended = before === undefined ? [] : [...before].filter(([key]) => !now.has(key))
    if (before === undefined) return
    // Answered, decided or timed out: it no longer asks for attention.
    for (const [, id] of ended) markShellNotificationRead(id)
    for (const item of addShellNotifications(arrived)) {
      const wait = newlyWaiting.get(item.id)
      if (!item.read && wait !== undefined && item.wait !== undefined) {
        // The same address can need a different decision, even the same
        // phase again after a judge retry. Only this occurrence can show.
        void showWaitNotification(
          { ...item.wait, path: wait.path, title: item.title, body: item.body, pushed: wait.pushed },
          () => current === generation && seen.get(source)?.get(wait.key) === item.id,
        )
      }
    }
  }

  const stopInbox = effect(() => {
    const status = hitlSourceStatus.value
    const approvals = pendingApprovals.value
    const asks = pendingAsks.value
    const gates = pendingGateApprovals.value
    const goals = pendingGoalConfirmations.value
    const observedAt = Date.now()
    // A list that was not read, or failed to, says nothing about what waits.
    if (status.approvals.kind === 'ok') {
      compare('approvals', approvals.map((item) => toolApprovalWaiting(item, observedAt)))
    }
    if (status.asks.kind === 'ok') {
      compare('asks', asks.map((item) => askWaiting(item, observedAt)))
    }
    if (status.gate.kind === 'ok') {
      compare('gate', gates.map((item) => gateWaiting(item, observedAt)).filter((item) => item !== null))
    }
    if (status.planning.kind === 'ok') {
      compare('planning', goals.map((item) => goalWaiting(item, observedAt)))
    }
  })

  // Only an installation response should advance this list. A permission
  // change can arrive while the Inbox still holds the previous account's rows.
  const stopInstallations = effect(() => {
    const installations = addonAsks.value
    if (canManageWorkspaceContent(authSession.peek()) && installations.kind === 'value' && !installations.stale) {
      compare('addon_asks', installations.data.asks.map(installationWaiting))
    }
  })
  const forgetInstallations = () => {
    const current = generation
    const paths = waitingPaths.get('addon_asks')
    seen.delete('addon_asks')
    waitingPaths.delete('addon_asks')
    clearWaitNotifications('addon_asks')
    if (paths && paths.size > 0) {
      void closeEndedWaitNotifications('addon_asks', path =>
        current === generation && paths.has(path) && !waitingPaths.get('addon_asks')?.has(path))
    }
  }
  const stopAccess = authSession.subscribe(session => {
    if (!canManageWorkspaceContent(session)) forgetInstallations()
  })

  return {
    reset: () => {
      generation += 1
      forgetInstallations()
      seen.clear()
      waitingPaths.clear()
    },
    stop: () => {
      generation += 1
      stopAccess()
      stopInstallations()
      stopInbox()
    },
  }
}
