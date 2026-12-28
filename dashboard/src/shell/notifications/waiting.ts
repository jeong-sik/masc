/**
 * Tells what began to wait for a person: a Keeper's question, a tool call or a
 * Gate request held for approval, a Goal whose completion needs a confirmation.
 *
 * It compares the lists the shell already reads for the top strip and the Inbox
 * count, so it sends no request of its own and is as fresh as they are. What
 * was waiting when the page opened is on that strip already: the first read of
 * a list only primes it.
 */

import { effect } from '@preact/signals-react'
import { addonAsks, addonAskKey } from '../../workspaces/runtime/addon-asks-read'
import { authSession, canManageWorkspaceContent } from '../../core/auth'
import type { LaneAddonAskRow } from '../../workspaces/runtime/types'
import { decodeApprovalQueuePhase } from '../../lib/gate-approval-labels'
import { readInstantMs } from '../../lib/format-time'
import { randomUuid } from '../../lib/uuid'
import { NAV_SUBTAB_COPY, type BilingualCopy } from '../../lib/copy'
import { inboxItemPath } from '../../routes/paths'
import type { ApprovalQueuePhase } from '../../types/gate'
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

/** The lists whose rows the Inbox asks a person to answer. Passing one as a
 *  `WaitSource` checks that the server's pushes use the same names. */
type WaitingSource = Exclude<HitlSourceKey, 'verification'>

interface WaitingItem {
  /** Names one wait for as long as it lasts. */
  readonly key: string
  /** The Inbox item: a Gate row keeps it while its phase changes. */
  readonly path: string
  readonly seed: ShellNotificationSeed
  /** The server pushes it; a row that cannot say counts as not. */
  readonly pushed: boolean
}

function waitingItem(
  key: string,
  seed: Omit<ShellNotificationSeed, 'href'>,
  path: string,
  pushedToOperator: boolean | null,
): WaitingItem {
  return { key, path, seed: { ...seed, href: path }, pushed: pushedToOperator === true }
}

const MS_PER_SECOND = 1000

function askedAtMs(seconds: number | null, observedAt: number): number {
  return seconds === null ? observedAt : seconds * MS_PER_SECOND
}

function askWaiting(ask: PendingAskItem, observedAt: number): WaitingItem {
  return waitingItem(ask.askId, {
    id: `ask:waiting:${ask.askId}`,
    kind: 'ask',
    title: { ko: `새 Keeper 질문 · ${ask.keeper}`, en: `Keeper question · ${ask.keeper}` },
    body: clipNotificationText(ask.prompt),
    at: askedAtMs(ask.askedAt, observedAt),
  }, inboxItemPath('keeper_ask', ask.askId), ask.pushedToOperator)
}

function installationWaiting(ask: LaneAddonAskRow): WaitingItem {
  const key = addonAskKey(ask)
  const count = ask.questions.length
  return waitingItem(key, {
    id: `ask:addon:${key}`,
    kind: 'ask',
    title: ask.title,
    body: { ko: `질문 ${count}개가 도착했어요.`, en: count === 1 ? '1 new question' : `${count} new questions` },
    at: ask.asked_at * MS_PER_SECOND,
  }, inboxItemPath('addon_ask', key), true)
}

const WAITING_FOR_APPROVAL: BilingualCopy = {
  ko: '승인이나 거절을 기다립니다.',
  en: 'Waiting for approval or rejection.',
}

/** Only the tool name can appear outside the dashboard. Its arguments and
 * the question can contain what the call would send. */
function toolDecision(tool: string, message: BilingualCopy): BilingualCopy {
  return { ko: `${tool} — ${message.ko}`, en: `${tool} — ${message.en}` }
}

function toolApprovalWaiting(approval: PendingApprovalItem, observedAt: number): WaitingItem {
  return waitingItem(approval.revision, {
    id: `approval:tool:${approval.revision}`,
    kind: 'approval',
    title: { ko: `도구 승인 요청 · ${approval.keeper}`, en: `Tool approval · ${approval.keeper}` },
    body: toolDecision(approval.tool || approval.toolCallId, WAITING_FOR_APPROVAL),
    at: askedAtMs(approval.askedAt, observedAt),
  }, inboxItemPath('tool_approval', approval.approvalId), approval.pushedToOperator)
}

function gatePhaseText(phase: Exclude<ApprovalQueuePhase, 'judging'> | null): BilingualCopy {
  switch (phase) {
    case 'queued': return WAITING_FOR_APPROVAL
    case 'human_required': return { ko: '자동 판정이 사람에게 넘겼습니다.', en: 'The Auto Judge needs a human decision.' }
    case 'blocked': return {
      ko: '자동 판정이 멈췄습니다. 재개하거나 직접 판정하세요.',
      en: 'The Auto Judge stopped. Resume it or decide yourself.',
    }
    case null: return {
      ko: `판정 단계를 알 수 없습니다. 「${NAV_SUBTAB_COPY.inbox.ko}」에서 확인하세요.`,
      en: `Approval status unknown. Check the ${NAV_SUBTAB_COPY.inbox.en}.`,
    }
  }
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
    title: { ko: `Gate 승인 요청 · ${gate.keeper}`, en: `Gate approval · ${gate.keeper}` },
    body: toolDecision(gate.toolName, gatePhaseText(phase)),
    // `requestedAt` is when the row was queued, not when a later phase began.
    at: phase === 'queued' ? askedAtMs(gate.requestedAt, observedAt) : observedAt,
  }, inboxItemPath('channel_gate', gate.id), gate.pushedToOperator)
}

function goalWaiting(goal: AwaitingGoal, observedAt: number): WaitingItem {
  return waitingItem(goal.goalId, {
    id: `approval:goal:${goal.goalId}`,
    kind: 'approval',
    title: { ko: 'Goal 완료 확인 요청', en: 'Confirm goal completion' },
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
    const waitingNow = new Set(items.map((item) => item.path))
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
