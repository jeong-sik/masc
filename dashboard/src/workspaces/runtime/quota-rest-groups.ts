import type { AccountLine, AccountUnreadCause } from './types'

export interface ReleaseSummary {
  readonly countdown: string
  readonly localTime: string | null
  readonly isSoon: boolean
  readonly isEstimated: boolean
  /** The release time is behind the clock. Whether the rest is lifted is known at the next read. */
  readonly hasPassed: boolean
}

export function causeBadgeStyle(tone: 'warn' | 'bad') {
  return tone === 'bad'
    ? { background: 'var(--err-soft)', border: '1px solid var(--err-border)', color: 'var(--err-fg)' }
    : { background: 'var(--warn-soft)', border: '1px solid var(--warn-border)', color: 'var(--warn-fg)' }
}

function pad2(n: number): string {
  return String(n).padStart(2, '0')
}

function isValidUnix(val: number | null | undefined): val is number {
  return typeof val === 'number' && Number.isFinite(val) && val > 0
}

export function formatLocalReleaseTime(
  untilUnix: number | null | undefined,
  nowUnix: number = Date.now() / 1000,
): string | null {
  if (!isValidUnix(untilUnix)) return null
  const effectiveNow = isValidUnix(nowUnix) ? nowUnix : Date.now() / 1000
  const target = new Date(untilUnix * 1000)
  const now = new Date(effectiveNow * 1000)
  const hhmm = `${pad2(target.getHours())}:${pad2(target.getMinutes())}`

  const startOfToday = new Date(now.getFullYear(), now.getMonth(), now.getDate())
  const startOfTarget = new Date(target.getFullYear(), target.getMonth(), target.getDate())
  const dayDiff = Math.round((startOfTarget.getTime() - startOfToday.getTime()) / 86_400_000)

  if (dayDiff === 0) return `오늘 ${hhmm}`
  if (dayDiff === 1) return `내일 ${hhmm}`
  return `${pad2(target.getMonth() + 1)}/${pad2(target.getDate())} ${hhmm}`
}

export function formatReleaseSummary(
  untilUnix: number | null | undefined,
  resetStated: boolean,
  nowUnix: number = Date.now() / 1000,
): ReleaseSummary {
  const isEstimated = !resetStated
  if (!isValidUnix(untilUnix)) {
    return { countdown: '미정', localTime: null, isSoon: false, isEstimated, hasPassed: false }
  }
  const effectiveNow = isValidUnix(nowUnix) ? nowUnix : Date.now() / 1000
  const rem = untilUnix - effectiveNow
  const localTime = formatLocalReleaseTime(untilUnix, effectiveNow)

  if (rem <= 0) {
    return { countdown: '해제됨', localTime, isSoon: false, isEstimated, hasPassed: true }
  }

  const isSoon = rem > 0 && rem <= 1800
  let countdown: string
  if (rem < 60) {
    countdown = `${Math.max(1, Math.round(rem))}초 후`
  } else if (rem < 3600) {
    countdown = `${Math.max(1, Math.floor(rem / 60))}분 후`
  } else if (rem < 86_400) {
    const hours = Math.floor(rem / 3600)
    const mins = Math.floor((rem % 3600) / 60)
    countdown = mins > 0 ? `${hours}시간 ${mins}분 후` : `${hours}시간 후`
  } else {
    const days = Math.floor(rem / 86_400)
    const hours = Math.floor((rem % 86_400) / 3600)
    countdown = hours > 0 ? `${days}일 ${hours}시간 후` : `${days}일 후`
  }

  return { countdown, localTime, isSoon, isEstimated, hasPassed: false }
}

/** The longest a tab that shows a rest goes without looking at the clock
 *  again. A rest the server still reports past its end is read for again at
 *  the next look. */
export const REST_LOOK_AGAIN_MS = 30_000
/** The server drops a rest on the first read after its end, by its own clock.
 *  The read that follows an end waits this long, so it is not a moment early. */
const REST_END_READ_MARGIN_MS = 1_000

/** How long after `nowMs` a tab that shows these rests looks at the clock
 *  again: when the next of them is over, or after the longest wait, whichever
 *  comes first. Null when nothing rests. */
export function restClockDelayMs(restEndsUnix: readonly number[], nowMs: number): number | null {
  if (restEndsUnix.length === 0) return null
  let delayMs = REST_LOOK_AGAIN_MS
  for (const endUnix of restEndsUnix) {
    const overInMs = endUnix * 1000 + REST_END_READ_MARGIN_MS - nowMs
    if (overInMs > 0 && overInMs < delayMs) delayMs = overInMs
  }
  return delayMs
}

/** Whether one of these rests is over on this page's clock. The answer that
 *  holds it was read before its end: the server has not been asked since. */
export function someRestIsOver(restEndsUnix: readonly number[], nowMs: number): boolean {
  return restEndsUnix.some((endUnix) => endUnix * 1000 <= nowMs)
}

/** What each unread cause means to the operator. */
export function accountUnreadCauseLabel(cause: AccountUnreadCause): string {
  switch (cause) {
    case 'source_unavailable':
      return '로그인 파일을 읽지 못함'
    case 'source_unrecognized':
      return '로그인 파일 형식을 모름'
    case 'not_reported':
      return '로그인 파일에 이메일 없음'
    case 'invalid_email':
      return '표시할 수 없는 이메일 값'
    case 'environment_credential':
      return '다른 자격 증명으로 실행'
  }
}

export function formatAccountEmailEntry(entry: AccountLine | string | undefined): string | null {
  if (entry === undefined) return null
  if (typeof entry === 'string') {
    const trimmed = entry.trim()
    return trimmed.length > 0 ? trimmed : null
  }
  if (entry.state === 'not_read') return `계정 미확인 (${accountUnreadCauseLabel(entry.cause)})`
  return [entry.email, ...(entry.plan ?? [])].join(' · ')
}
