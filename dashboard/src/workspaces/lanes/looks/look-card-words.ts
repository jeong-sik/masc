/** What the card of a flow says in words: what waits and who works on it, what was lost, and whose the flow is. */

import { formatRelativeTimeKo, SILENT_JACK_WORD } from '../../../patchbay/patchbay-model'
import { isSilentEvent, type SceneFlow, type SceneLine, type SceneLost } from '../../../flow-views/scene'

/** Of a receiver that a flow names and the workspace no longer has. */
export const GONE = '목록에 없는 Keeper'

/** Why the newest event did not arrive. `now` is null where the head of the card already says when that was. */
export function lostText({ events }: SceneLine, { what, at, why }: SceneLost, now: number | null): string {
  return [
    ...(events.length > 1 ? [`「${what}」`] : []),
    ...(now === null ? [] : [`${formatRelativeTimeKo(at, now)} 못 받음`]),
    why,
  ].join(' · ')
}

/** The events of a line that nobody sends any more. It waits for them for ever. */
export function silentText({ events }: SceneLine): string | null {
  const silent = events.filter(isSilentEvent)
  if (silent.length === 0) return null
  return silent.length === events.length ? SILENT_JACK_WORD : `${silent.map(event => `「${event.title}」`).join(', ')} ${SILENT_JACK_WORD}`
}

/** Null for a shared flow the reader may change: there is nothing to know about it. */
export function ownerText({ owner, canChange }: SceneFlow): string | null {
  switch (owner) {
    case 'mine': return '내 흐름'
    case 'other': return '다른 사람의 흐름'
    case 'shared': return canChange ? null : '공용 흐름'
  }
}
