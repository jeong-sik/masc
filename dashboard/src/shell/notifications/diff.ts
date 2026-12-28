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

import type { FeedBoardPostsQuery$data } from '../../__generated__/FeedBoardPostsQuery.graphql'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { ROUTE, entityPath } from '../../routes/paths'
import { scheduleHistoryRoute } from '../../routes/work-tasks-view'
import {
  runStatus,
  scheduleKey,
  scheduleRunFailure,
  type ScheduleRow,
} from '../../workspaces/work/schedule-observation'
import { jobWords } from '../../workspaces/models/words'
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

function scheduleWho(row: Pick<ScheduleRow, 'keeperName'>): string {
  return row.keeperName?.trim() || 'Lane'
}

function scheduleTitle(row: Pick<ScheduleRow, 'summary' | 'scheduleId'>): string {
  return row.summary?.trim() || row.scheduleId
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

const RUNTIME_ACCOUNT_CAUSE_TEXT: Readonly<Record<RuntimeAccountCause, string>> = {
  credential_rejected: '제공자가 이 계정의 키나 로그인을 거절했습니다. 「모델」 화면에서 키를 바꾸거나 다시 로그인하세요.',
  payment_refused: '구독이나 결제 문제로 거절됐습니다. 이 제공자의 구독, 결제 수단, 크레딧을 확인하세요. 조직 계정이면 관리자가 구독 로그인을 막았는지도 확인하세요.',
  every_request_refused: '가장 작은 요청까지 거절됐습니다. 결제나 사용 한도를 확인하세요.',
  key_unreadable: '이 계정에 쓸 키가 없습니다. 설정에 키 경로를 적거나, 적힌 키 파일이나 환경 변수를 고치세요. 모델 설정을 저장하거나 서버를 다시 켜면 돌아옵니다. 환경 변수는 서버를 다시 켜야 합니다.',
  home_unusable: 'Codex 홈의 config.toml을 쓸 수 없습니다. 원인은 서버 로그에 있습니다. 고친 뒤 모델 설정을 저장하거나 서버를 다시 켜야 돌아옵니다.',
}

/** `MM-DD HH:MM` in the viewer's zone: a stated release can be days away. */
function formatRuntimeRelease(epochMs: number): string {
  const d = new Date(epochMs)
  if (!Number.isFinite(d.getTime())) return '--'
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`
}

/** The screen that shows every subject of an alert. The server's own notice opens the same one
 *  (`dashboard_path`, server_runtime_alerts.ml). */
const RUNTIME_ALERT_HREF = ROUTE.models

function runtimeAlertTitle(alert: RuntimeAlertRow): string {
  switch (alert.kind) {
    case 'account_needs_person': return `계정 확인 필요 · ${alert.accounts.join(', ')}`
    case 'no_callable_candidate': return `지금 부를 모델 없음 · 「${alert.assignmentId}」 순서`
    case 'verifier_lane_blocked': return `내부 작업 막힘 · ${resolveCopy(jobWords(alert.laneId).name)}`
    case 'outside_mac_login': return 'masc를 다시 시작해 주세요'
  }
}

function runtimeAlertBody(alert: RuntimeAlertRow): string {
  switch (alert.kind) {
    case 'account_needs_person': return RUNTIME_ACCOUNT_CAUSE_TEXT[alert.cause]
    case 'no_callable_candidate':
      return `모든 모델이 쉽니다. 기다리는 Keeper: ${alert.keepers.join(', ')}. 먼저 풀리는 모델: ${alert.releaseModel}, ${formatRuntimeRelease(alert.releaseAt)}`
    case 'verifier_lane_blocked':
      if (alert.models.length === 0) return '이 일을 맡을 수 있는 계정이 없습니다. 꺼진 계정을 켜거나 새 계정을 연결하세요.'
      return alert.releaseAt !== null && alert.releaseModel !== null
        ? `모든 모델이 막혔습니다: ${alert.models.join(', ')}. 먼저 풀리는 모델: ${alert.releaseModel}, ${formatRuntimeRelease(alert.releaseAt)}`
        : `모든 모델이 막혔습니다: ${alert.models.join(', ')}. 저절로 풀리는 시각이 없습니다. 꺼진 계정이 있으면 켜고, 계정의 로그인과 한도, 모델의 도구 지원 설정, 공식 클라이언트의 업데이트를 확인하세요.`
    case 'outside_mac_login':
      return `masc가 지금 Mac 로그인 밖에서 돌고 있어 계정 로그인을 읽지 못합니다. Mac 화면에서 새로 연 터미널로 masc를 다시 시작하세요. 원격 접속(ssh)에서 다시 시작하면 풀리지 않습니다. 그래도 거절되는 계정만 다시 로그인하면 됩니다. 로그인을 읽지 못한 계정: ${alert.accounts.join(', ')}`
  }
}

/** The list does not say what cleared an alert: a model back, or Keepers moved or stopped. */
function runtimeAlertClearedTitle(alert: RuntimeAlertRow): string {
  switch (alert.kind) {
    case 'account_needs_person': return `계정 알림 풀림 · ${alert.accounts.join(', ')}`
    case 'no_callable_candidate': return `순서 알림 풀림 · 「${alert.assignmentId}」 순서`
    case 'verifier_lane_blocked': return `내부 작업 알림 풀림 · ${resolveCopy(jobWords(alert.laneId).name)}`
    case 'outside_mac_login': return 'Mac 로그인 알림 풀림'
  }
}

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
        title: `모델 알림 ${next.size}건`,
        body: clipNotificationText(
          feed.alerts.map((alert) => `${runtimeAlertTitle(alert)} — ${runtimeAlertBody(alert)}`).join(' / '),
          280,
        ),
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
        body: clipNotificationText(runtimeAlertBody(alert), 280),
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
        body: '모델 알림이 풀렸습니다.',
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
            title: `새 글 · ${post.author}`,
            body: clipNotificationText(post.title),
            at: createdAt,
            href: entityPath(ROUTE.knowledgeBoard, post.postId),
          })
        }
      } else if (prevCount !== null && replyCount !== null && replyCount > prevCount) {
        seeds.push({
          id: `board:comment:${post.postId}:${replyCount}`,
          kind: 'board',
          title: `새 답글 · ${post.author}의 글`,
          body: `「${clipNotificationText(post.title, 80)}」에 답글이 ${replyCount - prevCount}건 달렸습니다.`,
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
        const failure = scheduleRunFailure(run)
        const delivered = run.dispatchFinishedAt !== null && run.status === 'succeeded'
        // A new instance can already have a settled attempt when it enters the page.
        // Remember it silently, then report only transitions observed afterwards.
        if (prev !== undefined && !seen?.failed) {
          if (failure !== null) {
            seeds.push({
              id: `schedule:run:${key}:${attemptId}:failed`,
              kind: 'schedule',
              title: `예약 실행 실패 · ${scheduleWho(row)}`,
              body: `${clipNotificationText(scheduleTitle(row), 80)} — ${failure.label}${failure.reason ? `: ${clipNotificationText(failure.reason, 100)}` : ''}`,
              at: epochMs(failure.at ?? run.dispatchFinishedAt, observedAt),
              href: scheduleHistoryRoute(row.keeperName, row),
            })
          } else if (delivered && !seen?.delivered) {
            seeds.push({
              id: `schedule:run:${key}:${attemptId}:delivered`,
              kind: 'schedule',
              title: `예약 실행 · ${scheduleWho(row)}`,
              body: `${clipNotificationText(scheduleTitle(row), 80)} — ${runStatus(run, row.queueStatus)[0]}`,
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
      body: `${asked || '(질문 없음)'} — 대기 목록에서 빠졌습니다. 내용은 「${resolveCopy(NAV_SUBTAB_COPY.inbox)}」에서 확인하세요.`,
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
