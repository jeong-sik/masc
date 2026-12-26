/** The two modules a cable stands between. They are known even where this build does not know the event or the way in. */

import { parseModuleAddr, splitInJack, splitOutJack, type ParsedModuleAddr } from '../../../lib/patchbay-address'

export function senderOf(outJack: string): ParsedModuleAddr | null {
  const parts = splitOutJack(outJack)
  return parts === null ? null : parseModuleAddr(parts.module)
}

export function receiverOf(inJack: string): ParsedModuleAddr | null {
  const parts = splitInJack(inJack)
  return parts === null ? null : parseModuleAddr(parts.module)
}
