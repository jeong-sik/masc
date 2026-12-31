/**
 * How the connector feed groups the posts it has loaded, and where the reader
 * stopped (RFC connector-activity-is-read-as-posts-and-threads §3.2, §3.3).
 *
 * A post is one finished turn. Posts are grouped by ids the server gave; no
 * text is read to find a group. Both groups hold loaded posts only, so an
 * older page can add to them.
 */

import type { ConnectorFeed_turns$data } from '../../__generated__/ConnectorFeed_turns.graphql'
import type { KeeperTurnOtherCauseKind } from '../../__generated__/ConnectorFeed_turns.graphql'
import { entityPath, ROUTE } from '../../routes/paths'
import { calendarDay } from './connector-timeline-model'

export type FeedTurn = ConnectorFeed_turns$data['connectorTurns']['edges'][number]['node']
export type FeedSubject = FeedTurn['subjects'][number]

function otherCause(kind: KeeperTurnOtherCauseKind): string {
  switch (kind) {
    case 'KEEPER_ANSWER': return '맡긴 일의 답'
    case 'WORKSPACE_MESSAGE': return '작업 공간 메시지'
    case 'ROOM_MESSAGE': return '대화방 메시지'
    case 'ASK_ANSWER': return '질문의 답'
    case 'APPROVAL': return '승인 결과'
    case 'TOOL_RESULT': return '끝난 도구의 결과'
    case 'PATCHBAY_EVENT': return 'Patchbay 신호'
    case 'CHECK_RUN': return '검사 결과'
    case 'BOOTSTRAP': return 'Keeper 시작'
    case 'NOT_RECORDED': return '직접 요청이나 스스로 시작한 턴'
    default: {
      const unnamed: '%future added value' = kind
      return `알 수 없는 이유 (${unnamed}). 페이지를 새로고침하세요.`
    }
  }
}

/** What woke a turn, in words. */
export interface Cause {
  readonly kind: 'schedule' | 'task' | 'post' | 'other'
  readonly words: string
  /** The thread it names, the same for every turn it woke. `null` when it names none. */
  readonly thread: string | null
  /** The screen of the thing itself. */
  readonly path?: string
}

export function causeOf({ cause }: Pick<FeedTurn, 'cause'>): Cause {
  switch (cause.__typename) {
    case 'KeeperTurnScheduleCause':
      return {
        kind: 'schedule', thread: 'schedule:' + cause.scheduleId, words: '예약 · ' + (cause.title ?? cause.scheduleId),
        path: entityPath(ROUTE.workSchedules, cause.scheduleId),
      }
    case 'KeeperTurnTaskCause':
      return {
        kind: 'task', thread: 'task:' + cause.taskId, words: 'Task · ' + (cause.task?.title ?? cause.taskId),
        path: entityPath(ROUTE.workTasks, cause.taskId),
      }
    case 'KeeperTurnBoardCause':
      return {
        kind: 'post', thread: 'post:' + cause.postId, words: 'Board 글 · ' + (cause.post?.title ?? cause.postId),
        path: entityPath(ROUTE.knowledgeBoard, cause.postId),
      }
    case 'KeeperTurnOtherCause': {
      const words = otherCause(cause.kind)
      return { kind: 'other', thread: null, words: cause.sender ? `${words} · ${cause.sender}` : words }
    }
    default: {
      const unnamed: '%other' = cause.__typename
      return { kind: 'other', thread: null, words: `알 수 없는 이유 (${unnamed}). 페이지를 새로고침하세요.` }
    }
  }
}

/** Posts that belong together, newest first. */
export interface PostGroup {
  readonly key: string
  readonly latest: FeedTurn
  readonly turns: readonly FeedTurn[]
}

function groupBy(turns: readonly FeedTurn[], keysOf: (turn: FeedTurn) => readonly string[]): PostGroup[] {
  const groups = new Map<string, { key: string; latest: FeedTurn; turns: FeedTurn[] }>()
  for (const turn of turns) {
    for (const key of keysOf(turn)) {
      const group = groups.get(key)
      if (group) group.turns.push(turn)
      else groups.set(key, { key, latest: turn, turns: [turn] })
    }
  }
  return [...groups.values()]
}

/**
 * The threads of a feed that is newest first, in the order of their last
 * post. A turn whose cause names no thread stands alone.
 */
export function threadsOf(turns: readonly FeedTurn[]): PostGroup[] {
  return groupBy(turns, turn => [causeOf(turn).thread ?? 'turn:' + turn.id])
}

export function subjectKey({ providerId, label, reference }: FeedSubject): string {
  return JSON.stringify([providerId, label, reference])
}

export interface ContinuingSubject extends PostGroup {
  readonly subject: FeedSubject
}

/** The subjects that two or more loaded posts worked on, by last post and then by how many. */
export function continuingSubjects(turns: readonly FeedTurn[]): ContinuingSubject[] {
  const subjects = new Map(turns.flatMap(turn => turn.subjects.map(subject => [subjectKey(subject), subject] as const)))
  return groupBy(turns, turn => turn.subjects.map(subjectKey))
    .flatMap(group => {
      const subject = subjects.get(group.key)
      return subject && group.turns.length > 1 ? [{ ...group, subject }] : []
    })
    .sort((a, b) => b.latest.closedAt - a.latest.closedAt || b.turns.length - a.turns.length)
}

const SECOND_MS = 1000
const hourMinute = new Intl.DateTimeFormat('ko-KR', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
const monthDay = new Intl.DateTimeFormat('ko-KR', { month: 'long', day: 'numeric' })
const fullDay = new Intl.DateTimeFormat('ko-KR', { month: 'long', day: 'numeric', weekday: 'long' })

export const dayOf = (at: number) => calendarDay(new Date(at * SECOND_MS))
export const dayWords = (at: number) => fullDay.format(new Date(at * SECOND_MS))
export const isoTime = (at: number) => new Date(at * SECOND_MS).toISOString()

const DAY_SECONDS = 86_400

/** How much of a day has gone by since: 0 at that moment, and 1 from a day later on. */
export function dayGone(at: number, now: Date): number {
  return Math.min(1, Math.max(0, (now.getTime() / SECOND_MS - at) / DAY_SECONDS))
}

/** The time alone today, and the day before it otherwise. */
export function postTime(at: number, now: Date): string {
  const time = hourMinute.format(new Date(at * SECOND_MS))
  if (dayOf(at) === calendarDay(now)) return time
  const yesterday = new Date(now)
  yesterday.setDate(now.getDate() - 1)
  return (dayOf(at) === calendarDay(yesterday) ? '어제' : monthDay.format(new Date(at * SECOND_MS))) + ' ' + time
}

/**
 * When the newest post the reader has passed ended, in Unix seconds. It is
 * kept in this browser alone. `null` before the first visit, and for a value
 * this version did not write.
 */
export function readSeen(key: string | null): number | null {
  if (key === null) return null
  try {
    const saved = window.localStorage.getItem(key)
    const at = saved === null ? Number.NaN : Number(saved)
    return Number.isFinite(at) ? at : null
  } catch {
    return null
  }
}

/**
 * Keeps `at`, unless the reader got further in another tab. Whether the
 * browser holds their place.
 */
export function writeSeen(key: string, at: number): boolean {
  try {
    const seen = readSeen(key)
    if (seen === null || at > seen) window.localStorage.setItem(key, String(at))
    return true
  } catch {
    return false
  }
}
