/** The shared event label for drawings, cards and questions. */

import { outEventLabel, parseOutJack } from '../../../patchbay/patchbay-model'

export function eventLabel(outJack: string): string {
  const out = parseOutJack(outJack)
  return out === null ? '이름 모를 이벤트' : outEventLabel(out)
}
