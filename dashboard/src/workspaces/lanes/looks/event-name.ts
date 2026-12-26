/** What an event is called on the Lanes screen, wherever a look, a card or a question names one. */

import { outEventLabel, parseOutJack, type ParsedOutJack } from '../../../patchbay/patchbay-model'

/** An id without a space in it, such as `script_review`. A name somebody wrote stays as they wrote it. */
const ID = /^[\x21-\x7e]+$/

/** An event that this build does not know: the page is older than its server. */
const UNNAMED_EVENT = '이름 모를 이벤트'

const spaced = (name: string) => (ID.test(name) ? name.replace(/[_-]+/g, ' ').trim() || name : name)

/**
 * The rack's name for the event. An Add-on gives its outputs and actions an id and no title, and the server knows
 * no more than that id, so it is shown as words. Say the sender beside it: `requests` alone says little.
 */
function eventName(out: ParsedOutJack): string {
  switch (out.port.kind) {
    case 'addon_output': return spaced(outEventLabel(out))
    case 'addon_action_completed': return `${spaced(out.port.actionId)} 완료`
    default: return outEventLabel(out)
  }
}

export function eventLabel(outJack: string): string {
  const out = parseOutJack(outJack)
  return out === null ? UNNAMED_EVENT : eventName(out)
}
