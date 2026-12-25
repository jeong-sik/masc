/** What the card of a flow says in words: what waits and who works on it, what was lost, and whose the flow is. */

import { formatRelativeTimeKo, SILENT_JACK_WORD } from '../patchbay-model'
import { lengthText } from './look-parts'
import type { SceneFlow, SceneLine, SceneLost, ScenePassage } from './scene'

export const digits = (count: number) => count.toLocaleString('ko-KR')

/** Of a receiver that a flow names and the workspace no longer has. */
export const GONE = '목록에 없는 Keeper'

const isTaken = ({ waiting }: ScenePassage) => (waiting?.takenBy?.length ?? 0) > 0

function text(count: number, oldestAt: number | null, by: string | null, now: number): string | null {
  if (count === 0) return null
  return [
    `대기 ${digits(count)}`,
    ...(oldestAt === null ? [] : [`${lengthText(now - oldestAt)}째`]),
    ...(by === null ? [] : [by]),
  ].join(' · ')
}

const workers = (names: readonly string[]) => `${names[0]}${names.length > 1 ? ` 외 ${names.length - 1}명` : ''} 작업 중`

/**
 * The age of a row says how long nobody came for it, so it is told only of rows whose receiver works on none of them.
 * How many of its rows a turn took is not known: the count stays the whole of what the queue holds.
 */
export function flowWaitingText(flow: SceneFlow, now: number): string | null {
  const { waiting } = flow
  if (waiting === null) return '대기 모름'
  const left = flow.receivers.filter((receiver) => !isTaken(receiver)).flatMap((receiver) => receiver.waiting?.oldestAt ?? [])
  const names = waiting.takenBy ?? []
  const oldestAt = names.length === 0 ? waiting.oldestAt : left.length === 0 ? null : Math.min(...left)
  return text(waiting.count, oldestAt, names.length === 0 ? null : workers(names), now)
}

/** What waits before one receiver. Of a Keeper the words stand beside it, of a group they say who works. */
export function waitingText({ waiting }: ScenePassage, now: number, isGroup = false): string | null {
  if (waiting === null) return '대기 모름'
  const names = waiting.takenBy ?? []
  if (names.length === 0) return text(waiting.count, waiting.oldestAt, null, now)
  return text(waiting.count, null, isGroup ? workers(names) : '작업 중', now)
}

export const lineWaitingText = (line: SceneLine, now: number) => waitingText(line, now, line.to.kind !== 'keeper')

/** Why the newest event did not arrive. `now` is null where the head of the card already says when that was. */
export function lostText({ carries }: SceneLine, { what, at, why }: SceneLost, now: number | null): string {
  return [
    ...(carries.length > 1 ? [`「${what}」`] : []),
    ...(now === null ? [] : [`${formatRelativeTimeKo(at, now)} 못 받음`]),
    why,
  ].join(' · ')
}

/** The events of a line that nobody sends any more. It waits for them for ever. */
export function silentText({ carries, silent }: SceneLine): string | null {
  if (silent.length === 0) return null
  return silent.length === carries.length ? SILENT_JACK_WORD : `${silent.map((event) => `「${event}」`).join(', ')} ${SILENT_JACK_WORD}`
}

/** Null for a shared flow the reader may change: there is nothing to know about it. */
export function ownerText({ owner, canChange }: SceneFlow): string | null {
  switch (owner) {
    case 'mine': return '내 흐름'
    case 'other': return '다른 사람의 흐름'
    case 'shared': return canChange ? null : '공용 흐름'
  }
}
