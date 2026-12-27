import { lengthText } from './duration'
import { amount } from './kit/words'
import type { SceneFlow, SceneLine, ScenePassage } from './scene'

export const isTaken = ({ waiting }: ScenePassage) => (waiting?.takenBy?.length ?? 0) > 0

function text(count: number, oldestAt: number | null, by: string | null, now: number): string | null {
  if (count === 0) return null
  return [
    `대기 ${amount(count)}`,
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
