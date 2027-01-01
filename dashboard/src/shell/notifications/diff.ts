/**
 * Snapshot diffs that turn five existing dashboard feeds — Board, Tasks,
 * Keeper asks, schedules, the operator's runtime alerts — into shell
 * notifications.
 *
 * The feeds are re-read and compared; no event stream is the source. One
 * `NotificationDiffer` keeps the last accepted snapshot per feed, so:
 *
 * - the first accepted snapshot only primes the baseline. What was already
 *   there when the page opened is history, not news, and is never replayed.
 *   Runtime alerts are the exception: an alert is a block that still holds
 *   and waits for a person, so the first list read from a server and
 *   workspace is told once, together;
 * - a failed read leaves the baseline untouched. A partial schedule page
 *   updates only the rows it actually observed.
 * - every seed id is derived from the source's own identity (post id + comment
 *   count, Task and rejected submission, ask id, schedule key + attempt id), so
 *   re-observing the same event yields the same id and the store drops it.
 *
 * Only transitions the feeds can actually prove are reported. A Task verdict is
 * read from its status change (and the unanswered-rejection mark); a schedule
 * `due`/`running` blink is not, because a periodic re-read cannot be trusted to
 * catch it.
 */

import { askTarget } from '../../api/keeper-ask-target'
import type { FeedBoardPostsQuery$data } from '../../__generated__/FeedBoardPostsQuery.graphql'
import { NAV_SUBTAB_COPY, type BilingualCopy } from '../../lib/copy'
import { ROUTE, entityPath } from '../../routes/paths'
import { scheduleHistoryRoute } from '../../routes/work-tasks-view'
import {
  scheduleFailureDetail,
  scheduleKey,
  type ScheduleRow,
} from '../../workspaces/work/schedule-observation'
import { runReading } from '../../workspaces/work/schedule-run-reading'
import { runtimeAlertBody, runtimeAlertClearedTitle, runtimeAlertTitle, runtimeSummary } from './runtime-copy'
import type { TaskItem, TaskStatus } from '../../workspaces/work/types'
import { clipNotificationText, type ShellNotificationSeed } from './model'

export type BoardFeedPost = FeedBoardPostsQuery$data['boardPosts']['edges'][number]['node']

export type TaskFeedItem = Pick<
  TaskItem, 'id' | 'title' | 'status' | 'assignee' | 'updatedAt' | 'verificationId'
> & {
  readonly unansweredRejection: {
    readonly verificationId: string
    readonly committedAtMs: number
  } | null
}

interface TaskBaseline {
  readonly status: TaskStatus
  readonly verificationId: string | null
  readonly lastNotifiedReviewId: string | null
}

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

const STATUSES_THAT_MAY_END_IN_VERDICT: ReadonlySet<TaskStatus> = new Set<TaskStatus>([
  'Claimed', 'InProgress', 'AwaitingVerification',
])

/** Statuses a Task returns to when the completion authority rejects it. */
const STATUSES_AFTER_REJECTION: ReadonlySet<TaskStatus> = new Set<TaskStatus>([
  'Todo', 'Claimed', 'InProgress',
])

/** Why an account needs a person, as `GET /api/v1/runtime/alerts` names it. */
export type RuntimeAccountCause =
  | 'credential_rejected'
  | 'payment_refused'
  | 'every_request_refused'
  | 'key_unreadable'
  | 'home_unusable'

/** The server sends a subject's names only when there is at least one. */
export type NonEmptyNames = readonly [string, ...string[]]

/** One alert of the operator's runtime alert list. */
export type RuntimeAlertRow =
  | {
    readonly kind: 'account_needs_person'
    readonly scopeId: string
    /** The account by the name a person gave it. Several can share one key or login. */
    readonly accounts: NonEmptyNames
    readonly runtimeIds: NonEmptyNames
    readonly cause: RuntimeAccountCause
  }
  | {
    readonly kind: 'no_callable_candidate'
    readonly assignmentId: string
    /** Epoch milliseconds: the earliest release a provider stated. */
    readonly releaseAt: number
    /** A model with the name of its account. */
    readonly releaseModel: string
    readonly keepers: NonEmptyNames
  }
  | {
    readonly kind: 'verifier_lane_blocked'
    readonly laneId: string
    /** Empty when no account can do the job. */
    readonly models: readonly string[]
    /** Epoch milliseconds: the earliest stated release when one is known. */
    readonly releaseAt: number | null
    readonly releaseModel: string | null
  }
  | {
    /** The server runs outside the Mac's open login, so it cannot read the sign-ins of these accounts. */
    readonly kind: 'outside_mac_login'
    readonly accounts: NonEmptyNames
    readonly runtimeIds: NonEmptyNames
  }

export interface RuntimeAlertsFeed {
  /** Which server and workspace the list is about; a new one is a new list. */
  readonly instanceId: string
  readonly alerts: readonly RuntimeAlertRow[]
}

/** Keeps the ask memory bounded; ids are only used to tell "seen" from "new". */
const MAX_ASK_MEMORY = 500

function epochMs(iso: string | null | undefined, fallback: number): number {
  if (typeof iso !== 'string' || iso === '') return fallback
  const parsed = Date.parse(iso)
  return Number.isFinite(parsed) ? parsed : fallback
}

function taskNotice(task: TaskFeedItem, event: 'approved' | 'rejected' | 'returned'): Pick<ShellNotificationSeed, 'title' | 'body'> {
  const assignee = task.assignee?.trim()
  const description = clipNotificationText(task.title, 100)
  return {
    title: event === 'returned'
      ? { ko: '검증 대기에서 돌아온 Task', en: 'Task back from review' }
      : {
          ko: `Task ${event === 'approved' ? '승인' : '반려'} · ${assignee || '미배정'}`,
          en: `Task ${event} · ${assignee || 'Unassigned'}`,
        },
    body: description ? `[${task.id}] ${description}` : {
      ko: `[${task.id}] (제목 없음)`,
      en: `[${task.id}] (Untitled)`,
    },
  }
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
  /** Display text kept for the row that later leaves the active page. */
  readonly summary: string | null
  readonly keeperName: string | null
}

function named(title: BilingualCopy, name: string): BilingualCopy {
  return { ko: `${title.ko} · ${name}`, en: `${title.en} · ${name}` }
}

function scheduleWho(row: Pick<ScheduleRow, 'keeperName'>): string {
  return row.keeperName?.trim() || 'Lane'
}

function scheduleBody(
  row: Pick<ScheduleRow, 'summary' | 'scheduleId'>,
  status: BilingualCopy,
  reason?: string | null,
): BilingualCopy {
  const title = clipNotificationText(row.summary?.trim() || row.scheduleId, 80)
  const detail = reason ? `: ${clipNotificationText(reason, 100)}` : ''
  return { ko: `${title} — ${status.ko}${detail}`, en: `${title} — ${status.en}${detail}` }
}

/** What an alert is about. One whose cause, release or Keepers moved is the same alert. */
function runtimeAlertSubject(alert: RuntimeAlertRow): string {
  switch (alert.kind) {
    case 'account_needs_person': return `account:${alert.scopeId}`
    case 'no_callable_candidate': return `assignment:${alert.assignmentId}`
    case 'verifier_lane_blocked': return `verifier_lane:${alert.laneId}`
    case 'outside_mac_login': return 'mac_login'
  }
}

/** The screen that shows every subject of an alert. The server's own notice opens the same one
 *  (`dashboard_path`, server_runtime_alerts.ml). */
const RUNTIME_ALERT_HREF = ROUTE.models

export class NotificationDiffer {
  /** The replies of each post, by post id. `null` where they were never counted. */
  private board: Map<string, number | null> | null = null
  private boardNewestCreatedAt = 0
  private tasks: Map<string, TaskBaseline> | null = null
  private asks: Map<string, OpenAskFeedRow> | null = null
  private schedules: Map<string, ScheduleBaseline> | null = null
  private runtime: { readonly instanceId: string; readonly alerts: Map<string, RuntimeAlertRow> } | null = null

  /** Forgets every baseline; the next accepted snapshot per feed primes again. */
  reset(): void {
    this.board = null
    this.boardNewestCreatedAt = 0
    this.tasks = null
    this.asks = null
    this.schedules = null
    this.runtime = null
  }

  /**
   * The first list read from a server and workspace tells what holds, once and
   * together; its id names the alerts, so reading the same list again after a
   * reset adds no row. After that an alert is told when it appears and when it
   * goes, by its subject.
   */
  ingestRuntimeAlerts(feed: RuntimeAlertsFeed, observedAt: number): ShellNotificationSeed[] {
    const next = new Map<string, RuntimeAlertRow>()
    for (const alert of feed.alerts) next.set(runtimeAlertSubject(alert), alert)
    const prev = this.runtime
    this.runtime = { instanceId: feed.instanceId, alerts: next }
    if (prev === null || prev.instanceId !== feed.instanceId) {
      if (next.size === 0) return []
      const subjects = Array.from(next.keys()).sort()
      return [{
        id: `runtime:open:${feed.instanceId}:${subjects.join('\u0000')}`,
        kind: 'runtime',
        title: { ko: `모델 알림 ${next.size}건`, en: `${next.size} model ${next.size === 1 ? 'alert' : 'alerts'}` },
        body: runtimeSummary([...next.values()]),
        at: observedAt,
        href: RUNTIME_ALERT_HREF,
      }]
    }
    const seeds: ShellNotificationSeed[] = []
    for (const [subject, alert] of next) {
      if (prev.alerts.has(subject)) continue
      seeds.push({
        id: `runtime:raised:${feed.instanceId}:${subject}:${observedAt}`,
        kind: 'runtime',
        title: runtimeAlertTitle(alert),
        body: runtimeAlertBody(alert),
        at: observedAt,
        href: RUNTIME_ALERT_HREF,
      })
    }
    // An account that the Mac login alert names is still refused: its own alert
    // was replaced, not cleared.
    const outside = new Set(feed.alerts.flatMap((alert) => alert.kind === 'outside_mac_login' ? alert.runtimeIds : []))
    for (const [subject, alert] of prev.alerts) {
      if (next.has(subject)) continue
      if (alert.kind === 'account_needs_person' && alert.runtimeIds.some((id) => outside.has(id))) continue
      seeds.push({
        id: `runtime:cleared:${feed.instanceId}:${subject}:${observedAt}`,
        kind: 'runtime',
        title: runtimeAlertClearedTitle(alert),
        body: { ko: '모델 알림이 풀렸습니다.', en: 'The model alert has cleared.' },
        at: observedAt,
        href: RUNTIME_ALERT_HREF,
      })
    }
    return seeds
  }

  /** Without `countsReplies` the counts of `posts` can be too low, so the last ones stand. */
  ingestBoard(posts: readonly BoardFeedPost[], observedAt: number, countsReplies = true): ShellNotificationSeed[] {
    const seeds: ShellNotificationSeed[] = []
    const next = new Map<string, number | null>()
    for (const post of posts) {
      const prevCount = this.board?.get(post.postId)
      const replyCount = countsReplies ? post.replyCount : prevCount ?? null
      next.set(post.postId, replyCount)
      if (this.board === null) {
        this.boardNewestCreatedAt = Math.max(this.boardNewestCreatedAt, epochMs(post.createdAtIso, 0))
        continue
      }
      if (post.postKind === 'AUTOMATION' || post.postKind === 'SYSTEM') continue
      const createdAt = epochMs(post.createdAtIso, Number.NaN)
      if (prevCount === undefined) {
        // Unknown to the baseline. A post is new only when it is younger than
        // every post the baseline held; an older post re-entering the window
        // (a reply lifted it) is not news.
        if (!Number.isNaN(createdAt) && createdAt > this.boardNewestCreatedAt) {
          seeds.push({
            id: `board:post:${post.postId}`,
            kind: 'board',
            title: named({ ko: '새 글', en: 'New post' }, post.author),
            body: clipNotificationText(post.title),
            at: createdAt,
            href: entityPath(ROUTE.knowledgeBoard, post.postId),
          })
        }
      } else if (prevCount !== null && replyCount !== null && replyCount > prevCount) {
        const replies = replyCount - prevCount
        const title = clipNotificationText(post.title, 80)
        seeds.push({
          id: `board:comment:${post.postId}:${replyCount}`,
          kind: 'board',
          title: { ko: `새 답글 · ${post.author}의 글`, en: `New reply · Post by ${post.author}` },
          body: {
            ko: `「${title}」에 답글이 ${replies}건 달렸습니다.`,
            en: `${replies} ${replies === 1 ? 'reply' : 'replies'} to “${title}”`,
          },
          at: observedAt,
          href: entityPath(ROUTE.knowledgeBoard, post.postId),
        })
      }
      if (!Number.isNaN(createdAt)) this.boardNewestCreatedAt = Math.max(this.boardNewestCreatedAt, createdAt)
    }
    this.board = next
    return seeds
  }

  ingestTasks(tasks: readonly TaskFeedItem[], observedAt: number): ShellNotificationSeed[] {
    const seeds: ShellNotificationSeed[] = []
    const next = new Map<string, TaskBaseline>()
    for (const task of tasks) {
      const previous = this.tasks?.get(task.id)
      // A resubmission can be rejected between reads. Delivery and a new
      // assignee do not change which submission received the verdict.
      const rejection = task.unansweredRejection
      // A release can retire the rejection before this read. The review
      // we saw end identifies that transition only. A different submission
      // could have replaced it, and a different person could own the Task.
      const endedWait = previous?.status === 'AwaitingVerification' && STATUSES_AFTER_REJECTION.has(task.status)
        ? previous.verificationId : null
      const reviewId = rejection?.verificationId ?? endedWait
      next.set(task.id, {
        status: task.status,
        verificationId: task.verificationId,
        lastNotifiedReviewId: reviewId ?? previous?.lastNotifiedReviewId ?? null,
      })
      if (previous === undefined) continue
      const href = entityPath(ROUTE.workTasks, task.id)
      if (task.status === 'Done' && STATUSES_THAT_MAY_END_IN_VERDICT.has(previous.status)) {
        seeds.push({
          id: `task:verdict:${task.id}:${task.updatedAt ?? 'done'}`,
          kind: 'task',
          ...taskNotice(task, 'approved'),
          at: epochMs(task.updatedAt, observedAt),
          href,
        })
        continue
      }
      if (reviewId !== null && reviewId !== previous.lastNotifiedReviewId) {
        const event = rejection === null ? 'returned' : 'rejected'
        seeds.push({
          id: `task:${event}:${JSON.stringify([task.id, reviewId])}`,
          kind: 'task',
          ...taskNotice(task, event),
          at: rejection?.committedAtMs ?? epochMs(task.updatedAt, observedAt),
          href,
        })
      }
    }
    this.tasks = next
    return seeds
  }

  /**
   * Accepts the current open-asks snapshot and returns the asks that left it
   * since the baseline. Why they left is not in this feed: the caller reads the
   * resolution and builds the seed with `askSeed`.
   */
  ingestOpenAsks(rows: readonly OpenAskFeedRow[]): OpenAskFeedRow[] {
    const next = new Map<string, OpenAskFeedRow>()
    for (const row of rows) next.set(askTarget(row), row)
    const settled: OpenAskFeedRow[] = []
    if (this.asks !== null) {
      for (const [key, row] of this.asks) {
        if (!next.has(key)) settled.push(row)
      }
    }
    if (next.size > MAX_ASK_MEMORY) {
      // Open asks come first in the feed's own order; keep the newest ids.
      const trimmed = new Map<string, OpenAskFeedRow>()
      for (const [key, row] of next) {
        if (trimmed.size >= MAX_ASK_MEMORY) break
        trimmed.set(key, row)
      }
      this.asks = trimmed
    } else {
      this.asks = next
    }
    return settled
  }

  ingestSchedules(rows: readonly ScheduleRow[], observedAt: number, complete = true): ShellNotificationSeed[] {
    const seeds: ShellNotificationSeed[] = []
    const next = new Map<string, ScheduleBaseline>()
    const present = new Set<string>()
    for (const row of rows) {
      const key = scheduleKey(row)
      present.add(row.scheduleId)
      const prev = this.schedules?.get(key)
      const run = row.lastWake
      let base: ScheduleBaseline = {
        scheduleId: row.scheduleId,
        scheduleInstanceId: row.scheduleInstanceId,
        summary: row.summary,
        keeperName: row.keeperName,
        attemptId: prev?.attemptId ?? null,
        delivered: prev?.delivered ?? false,
        failed: prev?.failed ?? false,
      }
      if (run !== null && run.attemptId !== null) {
        const attemptId = run.attemptId
        const seen = prev?.attemptId === attemptId ? prev : undefined
        const failure = scheduleFailureDetail(run)
        const delivered = run.dispatchFinishedAt !== null && run.status === 'succeeded'
        // A new instance can already have a settled attempt when it enters the page.
        // Remember it silently, then report only transitions observed afterwards.
        if (prev !== undefined && !seen?.failed) {
          if (failure !== null) {
            seeds.push({
              id: `schedule:run:${key}:${attemptId}:failed`,
              kind: 'schedule',
              title: named({ ko: '예약 실행 실패', en: 'Scheduled run failed' }, scheduleWho(row)),
              body: scheduleBody(row, failure.label, failure.reason),
              at: epochMs(failure.at ?? run.dispatchFinishedAt, observedAt),
              href: scheduleHistoryRoute(row.keeperName, row),
            })
          } else if (delivered && !seen?.delivered) {
            seeds.push({
              id: `schedule:run:${key}:${attemptId}:delivered`,
              kind: 'schedule',
              title: named({ ko: '예약 실행', en: 'Scheduled run' }, scheduleWho(row)),
              body: scheduleBody(row, runReading(run, row.queueStatus)[0]),
              at: epochMs(run.dispatchFinishedAt, observedAt),
              href: scheduleHistoryRoute(row.keeperName, row),
            })
          }
        }
        if (failure !== null || delivered) {
          base = {
            ...base, attemptId,
            delivered: delivered || seen?.delivered === true,
            failed: failure !== null || seen?.failed === true,
          }
        }
      }
      next.set(key, base)
    }
    if (this.schedules !== null) {
      for (const [key, prev] of this.schedules) {
        // Seeing the same schedule under a new instance retires the old baseline,
        // even on a partial page. Only a complete page can prove an absence.
        if (present.has(prev.scheduleId)) continue
        if (!complete) {
          next.set(key, prev)
          continue
        }
        seeds.push({
          id: `schedule:end:${prev.scheduleId}:${key}`,
          kind: 'schedule',
          title: named({ ko: '예약 종료', en: 'Schedule ended' }, scheduleWho(prev)),
          body: scheduleBody(prev, {
            ko: '활성 예약에서 빠졌습니다(완료·실패·만료·취소). 예약 화면에서 결과를 확인하세요.',
            en: 'No longer active. Check Schedules to see whether it completed, failed, expired or was cancelled.',
          }),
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
  const question = { ko: asked || '(질문 없음)', en: asked || '(No question)' }
  if (resolution === null) {
    return {
      id: `ask:settled:${askTarget(row)}`,
      kind: 'ask',
      title: named({ ko: '질문 대기 종료', en: 'Question no longer pending' }, row.keeper),
      body: {
        ko: `${question.ko} — 대기 목록에서 빠졌습니다. 내용은 「${NAV_SUBTAB_COPY.inbox.ko}」에서 확인하세요.`,
        en: `${question.en} — No longer pending. Check ${NAV_SUBTAB_COPY.inbox.en} for details.`,
      },
      at: observedAt,
      href: ROUTE.workInbox,
    }
  }
  if (resolution.state === 'withdrawn') {
    const reason = resolution.reason ? ` — ${clipNotificationText(resolution.reason, 100)}` : ''
    return {
      id: `ask:withdrawn:${askTarget(row)}`,
      kind: 'ask',
      title: named({ ko: 'Ask 철회', en: 'Question withdrawn' }, row.keeper),
      body: { ko: question.ko + reason, en: question.en + reason },
      at: resolution.at ?? observedAt,
      href: ROUTE.workInbox,
    }
  }
  return {
    id: `ask:answered:${askTarget(row)}`,
    kind: 'ask',
    title: named({ ko: 'Ask 답변 도착', en: 'Question answered' }, row.keeper),
    body: { ko: `${question.ko} — 답변이 기록됐습니다.`, en: `${question.en} — An answer was recorded.` },
    at: resolution.at ?? observedAt,
    href: ROUTE.workInbox,
  }
}
