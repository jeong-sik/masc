/**
 * Snapshot diffs that turn four existing dashboard feeds — Board, Tasks,
 * Keeper asks, schedules — into shell notifications.
 *
 * The feeds are re-read and compared; no event stream is the source. One
 * `NotificationDiffer` keeps the last accepted snapshot per feed, so:
 *
 * - the first accepted snapshot only primes the baseline. What was already
 *   there when the page opened is history, not news, and is never replayed;
 * - a failed or partial read is not ingested, so a gap never reads as events;
 * - every seed id is derived from the source's own identity (post id + comment
 *   count, task id + verdict stamp, ask id, schedule key + attempt id), so
 *   re-observing the same event yields the same id and the store drops it.
 *
 * Only transitions the feeds can actually prove are reported. A Task verdict is
 * read from its status change (and the unanswered-rejection mark); a schedule
 * `due`/`running` blink is not, because a periodic re-read cannot be trusted to
 * catch it.
 */

import { ROUTE, entityPath } from '../../routes/paths'
import { scheduleHistoryRoute } from '../../routes/work-tasks-view'
import type { BoardPostItem } from '../../workspaces/knowledge/types'
import {
  runStatus,
  scheduleKey,
  scheduleRunFailure,
  type ScheduleRow,
} from '../../workspaces/work/schedule-observation'
import type { TaskItem, TaskStatus } from '../../workspaces/work/types'
import { clipNotificationText, type ShellNotificationSeed } from './model'

export type BoardFeedPost = Pick<
  BoardPostItem, 'id' | 'title' | 'author' | 'commentCount' | 'createdAt' | 'postKind'
>

export type TaskFeedItem = Pick<
  TaskItem, 'id' | 'title' | 'status' | 'assignee' | 'updatedAt' | 'unansweredRejection'
>

/** An ask as the open-asks feed shows it. */
export interface OpenAskFeedRow {
  readonly askId: string
  readonly keeper: string
  readonly promptSummary: string | null
}

/**
 * How an ask that left the open set was resolved, as far as the operator feed
 * can tell. The feed says *that* an answer was recorded and when; what was
 * answered is not part of it.
 */
export type AskResolutionFeed =
  | { readonly state: 'answered'; readonly at: number | null }
  | { readonly state: 'withdrawn'; readonly at: number | null; readonly reason: string | null }

const STATUSES_THAT_MAY_END_IN_VERDICT: ReadonlySet<string> = new Set<TaskStatus>([
  'Claimed', 'InProgress', 'AwaitingVerification',
])

/** Statuses a Task returns to when the completion authority rejects it. */
const STATUSES_AFTER_REJECTION: ReadonlySet<string> = new Set<TaskStatus>([
  'Todo', 'Claimed', 'InProgress',
])

/** Keeps the ask memory bounded; ids are only used to tell "seen" from "new". */
const MAX_ASK_MEMORY = 500

function epochMs(iso: string | null | undefined, fallback: number): number {
  if (typeof iso !== 'string' || iso === '') return fallback
  const parsed = Date.parse(iso)
  return Number.isFinite(parsed) ? parsed : fallback
}

function taskWho(task: TaskFeedItem): string {
  const assignee = task.assignee?.trim()
  return assignee ? assignee : '미배정'
}

interface ScheduleRunBaseline {
  readonly attemptId: string | null
  /** The attempt's delivery was already reported for this schedule. */
  readonly delivered: boolean
  /** The attempt's failure was already reported for this schedule. */
  readonly failed: boolean
}

interface ScheduleBaseline extends ScheduleRunBaseline {
  readonly scheduleId: string
  readonly scheduleInstanceId: string | null
  readonly status: string | null
  /** Display text kept for the row that later leaves the active page. */
  readonly summary: string | null
  readonly keeperName: string | null
}

function scheduleWho(row: Pick<ScheduleRow, 'keeperName'>): string {
  return row.keeperName?.trim() || 'Lane'
}

function scheduleTitle(row: Pick<ScheduleRow, 'summary' | 'scheduleId'>): string {
  return row.summary?.trim() || row.scheduleId
}

export class NotificationDiffer {
  private board: Map<string, number> | null = null
  private boardNewestCreatedAt = 0
  private tasks: Map<string, string> | null = null
  private taskRejections: Map<string, boolean> | null = null
  private asks: Map<string, OpenAskFeedRow> | null = null
  private schedules: Map<string, ScheduleBaseline> | null = null

  /** Forgets every baseline; the next accepted snapshot per feed primes again. */
  reset(): void {
    this.board = null
    this.boardNewestCreatedAt = 0
    this.tasks = null
    this.taskRejections = null
    this.asks = null
    this.schedules = null
  }

  ingestBoard(posts: readonly BoardFeedPost[], observedAt: number): ShellNotificationSeed[] {
    const seeds: ShellNotificationSeed[] = []
    const next = new Map<string, number>()
    for (const post of posts) {
      next.set(post.id, post.commentCount)
      if (this.board === null) {
        this.boardNewestCreatedAt = Math.max(this.boardNewestCreatedAt, epochMs(post.createdAt, 0))
        continue
      }
      if (post.postKind === 'automation' || post.postKind === 'system') continue
      const createdAt = epochMs(post.createdAt, Number.NaN)
      const prevCount = this.board.get(post.id)
      if (prevCount === undefined) {
        // Unknown to the baseline. A post is new only when it is younger than
        // every post the baseline held; an older post re-entering the window
        // (a reply lifted it) is not news.
        if (!Number.isNaN(createdAt) && createdAt > this.boardNewestCreatedAt) {
          seeds.push({
            id: `board:post:${post.id}`,
            kind: 'board',
            title: `새 글 · ${post.author}`,
            body: clipNotificationText(post.title) || '(제목 없음)',
            at: createdAt,
            href: entityPath(ROUTE.knowledgeBoard, post.id),
          })
        }
      } else if (post.commentCount > prevCount) {
        seeds.push({
          id: `board:comment:${post.id}:${post.commentCount}`,
          kind: 'board',
          title: `새 답글 · ${post.author}의 글`,
          body: `「${clipNotificationText(post.title, 80) || '(제목 없음)'}」에 답글이 ${post.commentCount - prevCount}건 달렸습니다.`,
          at: observedAt,
          href: entityPath(ROUTE.knowledgeBoard, post.id),
        })
      }
      if (!Number.isNaN(createdAt)) this.boardNewestCreatedAt = Math.max(this.boardNewestCreatedAt, createdAt)
    }
    this.board = next
    return seeds
  }

  ingestTasks(tasks: readonly TaskFeedItem[], observedAt: number): ShellNotificationSeed[] {
    const seeds: ShellNotificationSeed[] = []
    const next = new Map<string, string>()
    const nextRejections = new Map<string, boolean>()
    for (const task of tasks) {
      next.set(task.id, task.status)
      const rejected = task.unansweredRejection !== null && task.unansweredRejection !== undefined
      nextRejections.set(task.id, rejected)
      if (this.tasks === null || this.taskRejections === null) continue
      const prevStatus = this.tasks.get(task.id)
      if (prevStatus === undefined) continue
      const wasRejected = this.taskRejections.get(task.id) ?? false
      const href = entityPath(ROUTE.workTasks, task.id)
      const what = `[${task.id}] ${clipNotificationText(task.title, 100) || '(제목 없음)'}`
      if (prevStatus !== 'Done' && task.status === 'Done' && STATUSES_THAT_MAY_END_IN_VERDICT.has(prevStatus)) {
        seeds.push({
          id: `task:verdict:${task.id}:${task.updatedAt ?? 'done'}`,
          kind: 'task',
          title: `Task 승인 · ${taskWho(task)}`,
          body: what,
          at: epochMs(task.updatedAt, observedAt),
          href,
        })
        continue
      }
      const returnedFromVerification = prevStatus === 'AwaitingVerification'
        && STATUSES_AFTER_REJECTION.has(task.status)
      if (returnedFromVerification || (!wasRejected && rejected)) {
        seeds.push({
          id: `task:verdict:${task.id}:${task.updatedAt ?? 'rejected'}`,
          kind: 'task',
          title: `Task 거절 · ${taskWho(task)}`,
          body: what,
          at: epochMs(task.updatedAt, observedAt),
          href,
        })
      }
    }
    this.tasks = next
    this.taskRejections = nextRejections
    return seeds
  }

  /**
   * Accepts the current open-asks snapshot and returns the asks that left it
   * since the baseline. Why they left is not in this feed: the caller reads the
   * resolution and builds the seed with `askSeed`.
   */
  ingestOpenAsks(rows: readonly OpenAskFeedRow[]): OpenAskFeedRow[] {
    const next = new Map<string, OpenAskFeedRow>()
    for (const row of rows) next.set(row.askId, row)
    const settled: OpenAskFeedRow[] = []
    if (this.asks !== null) {
      for (const [askId, row] of this.asks) {
        if (!next.has(askId)) settled.push(row)
      }
    }
    if (next.size > MAX_ASK_MEMORY) {
      // Open asks come first in the feed's own order; keep the newest ids.
      const trimmed = new Map<string, OpenAskFeedRow>()
      for (const [askId, row] of next) {
        if (trimmed.size >= MAX_ASK_MEMORY) break
        trimmed.set(askId, row)
      }
      this.asks = trimmed
    } else {
      this.asks = next
    }
    return settled
  }

  ingestSchedules(rows: readonly ScheduleRow[], observedAt: number): ShellNotificationSeed[] {
    const seeds: ShellNotificationSeed[] = []
    const next = new Map<string, ScheduleBaseline>()
    const keyByScheduleId = new Map<string, string>()
    for (const row of rows) {
      const key = scheduleKey(row)
      keyByScheduleId.set(row.scheduleId, key)
      const prev = this.schedules?.get(key) ?? null
      const run = row.lastWake
      let base: ScheduleBaseline = {
        scheduleId: row.scheduleId,
        scheduleInstanceId: row.scheduleInstanceId,
        status: typeof row.status === 'string' ? row.status : row.status?.kind === 'unknown' ? row.status.raw : null,
        summary: row.summary,
        keeperName: row.keeperName,
        attemptId: prev?.attemptId ?? null,
        delivered: prev?.delivered ?? false,
        failed: prev?.failed ?? false,
      }
      if (prev !== null && run !== null && run.attemptId !== null) {
        const attemptId = run.attemptId
        if (prev.attemptId !== attemptId) {
          const failure = scheduleRunFailure(run)
          const delivered = run.dispatchFinishedAt !== null && run.status === 'succeeded'
          if (failure !== null) {
            seeds.push({
              id: `schedule:run:${key}:${attemptId}:failed`,
              kind: 'schedule',
              title: `예약 실행 실패 · ${scheduleWho(row)}`,
              body: `${clipNotificationText(scheduleTitle(row), 80)} — ${failure.label}${failure.reason ? `: ${clipNotificationText(failure.reason, 100)}` : ''}`,
              at: epochMs(failure.at ?? run.dispatchFinishedAt, observedAt),
              href: scheduleHistoryRoute(row.keeperName, row),
            })
            base = { ...base, attemptId, failed: true }
          } else if (delivered) {
            seeds.push({
              id: `schedule:run:${key}:${attemptId}:delivered`,
              kind: 'schedule',
              title: `예약 실행 · ${scheduleWho(row)}`,
              body: `${clipNotificationText(scheduleTitle(row), 80)} — ${runStatus(run, row.queueStatus)[0]}`,
              at: epochMs(run.dispatchFinishedAt, observedAt),
              href: scheduleHistoryRoute(row.keeperName, row),
            })
            base = { ...base, attemptId, delivered: true }
          }
          // An attempt still in flight does not advance the baseline: the next
          // read sees it again and reports it once it settles.
        } else {
          if (!prev.delivered && run.dispatchFinishedAt !== null && run.status === 'succeeded') {
            seeds.push({
              id: `schedule:run:${key}:${attemptId}:delivered`,
              kind: 'schedule',
              title: `예약 실행 · ${scheduleWho(row)}`,
              body: `${clipNotificationText(scheduleTitle(row), 80)} — ${runStatus(run, row.queueStatus)[0]}`,
              at: epochMs(run.dispatchFinishedAt, observedAt),
              href: scheduleHistoryRoute(row.keeperName, row),
            })
            base = { ...base, delivered: true }
          }
          if (!prev.failed) {
            const failure = scheduleRunFailure(run)
            if (failure !== null) {
              seeds.push({
                id: `schedule:run:${key}:${attemptId}:failed`,
                kind: 'schedule',
                title: `예약 실행 실패 · ${scheduleWho(row)}`,
                body: `${clipNotificationText(scheduleTitle(row), 80)} — ${failure.label}${failure.reason ? `: ${clipNotificationText(failure.reason, 100)}` : ''}`,
                at: epochMs(failure.at ?? run.dispatchFinishedAt, observedAt),
                href: scheduleHistoryRoute(row.keeperName, row),
              })
              base = { ...base, failed: true }
            }
          }
        }
      }
      next.set(key, base)
    }
    if (this.schedules !== null) {
      for (const [key, prev] of this.schedules) {
        if (next.has(key)) continue
        // A replaced request shows up again under a new instance key: an edit,
        // not an end.
        if (keyByScheduleId.get(prev.scheduleId) !== undefined && keyByScheduleId.get(prev.scheduleId) !== key) continue
        seeds.push({
          id: `schedule:end:${prev.scheduleId}:${key}`,
          kind: 'schedule',
          title: `예약 종료 · ${prev.keeperName?.trim() || 'Lane'}`,
          body: `${clipNotificationText(prev.summary?.trim() || prev.scheduleId, 80)} — 활성 예약에서 빠졌습니다(완료·실패·만료·취소). 예약 화면에서 결과를 확인하세요.`,
          at: observedAt,
          href: scheduleHistoryRoute(prev.keeperName, prev),
        })
      }
    }
    this.schedules = next
    return seeds
  }
}

/** Builds the notification for an ask that left the open set. */
export function askSeed(
  row: OpenAskFeedRow,
  resolution: AskResolutionFeed | null,
  observedAt: number,
): ShellNotificationSeed {
  const asked = clipNotificationText(row.promptSummary ?? '', 100)
  if (resolution === null) {
    return {
      id: `ask:settled:${row.askId}`,
      kind: 'ask',
      title: `Ask 처리됨 · ${row.keeper}`,
      body: `${asked || '(질문 없음)'} — 대기 목록에서 빠졌습니다. 내용은 Inbox에서 확인하세요.`,
      at: observedAt,
      href: ROUTE.workInbox,
    }
  }
  if (resolution.state === 'withdrawn') {
    return {
      id: `ask:withdrawn:${row.askId}`,
      kind: 'ask',
      title: `Ask 철회 · ${row.keeper}`,
      body: `${asked || '(질문 없음)'}${resolution.reason ? ` — ${clipNotificationText(resolution.reason, 100)}` : ''}`,
      at: resolution.at ?? observedAt,
      href: ROUTE.workInbox,
    }
  }
  return {
    id: `ask:answered:${row.askId}`,
    kind: 'ask',
    title: `Ask 답변 도착 · ${row.keeper}`,
    body: `${asked || '(질문 없음)'} — 답변이 기록됐습니다.`,
    at: resolution.at ?? observedAt,
    href: ROUTE.workInbox,
  }
}
