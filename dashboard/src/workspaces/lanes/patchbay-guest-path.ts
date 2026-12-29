/** Whose Slack guests lose their answers with a patch, and what the rack says before it deletes one. */

import { parseWriterFilter } from '../../patchbay/patchbay-writer-filter'
import { carriesConnector, parseInJack, parseOutJack, type PatchbayPatch } from '../../patchbay/patchbay-model'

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
  return `${keepers.join(', ')}에 초대한 Slack 손님이 있으면, 삭제한 뒤에는 답을 받지 못합니다. `
    + '패치를 끄면 설정은 남지만, 꺼 둔 동안에는 손님이 답을 받지 못합니다.'
}
