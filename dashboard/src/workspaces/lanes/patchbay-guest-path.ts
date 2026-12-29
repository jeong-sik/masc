/** Whose Slack guests lose their answers with a patch, and what the rack says before it deletes one. */

import { parseWriterFilter } from '../../patchbay/patchbay-writer-filter'
import { carriesConnector, parseInJack, parseOutJack, type PatchbayCable, type PatchbayPatch } from '../../patchbay/patchbay-model'

/** Candidate reply settings for these Keepers in one patch. Only the
 *  server can decide whether a given reply passes its writer and gate. */
export function connectorReplies(cables: readonly PatchbayCable[], keepers: readonly string[]) {
  return cables.flatMap(cable => {
    const from = parseOutJack(cable.fromJack)
    if (from?.port.kind !== 'connector_answer' || from.owner.kind !== 'keeper' || !keepers.includes(from.owner.name)) return []
    const to = parseInJack(cable.toJack)
    if (to?.port.kind !== 'connector_reply' || to.target.kind !== 'keeper' || to.target.name !== from.owner.name) return []
    return [{ keeper: from.owner.name, cable }]
  })
}

function mayCarryGuests(whenFilter: string): boolean {
  const filter = parseWriterFilter(whenFilter)
  switch (filter.kind) {
    case 'any':
      return true
    case 'writer':
      return filter.writers.includes('guest')
    // A newer server's selection, which this page cannot read, may name guests.
    case 'unsupported':
      return true
  }
}

/**
 * The Keepers whose guests this patch serves: a guest's request and the answer to it each need their own cable, so
 * without either one the guest gets no answer. A patch that is off serves nobody.
 */
export function guestPathKeepers(patch: Pick<PatchbayPatch, 'enabled' | 'cables'>): readonly string[] {
  if (!patch.enabled) return []
  const keepers = new Set<string>()
  for (const cable of patch.cables) {
    if (!carriesConnector(cable) || !mayCarryGuests(cable.whenFilter)) continue
    for (const end of [parseOutJack(cable.fromJack)?.owner, parseInJack(cable.toJack)?.target]) {
      if (end?.kind === 'keeper') keepers.add(end.name)
    }
  }
  return [...keepers].sort()
}

/** What a deletion of the stored patch takes from guests. Null when it takes nothing. */
export function guestsLostWarning(stored: PatchbayPatch | null): string | null {
  const keepers = stored === null ? [] : guestPathKeepers(stored)
  if (keepers.length === 0) return null
  return `${keepers.join(', ')}의 Slack 초대 손님과 멘션 허용 목록의 멤버는 삭제한 뒤에 답을 받지 못합니다. `
    + '패치를 끄면 설정은 남습니다. 꺼 둔 동안에는 손님에게 답하지 않습니다.'
}
