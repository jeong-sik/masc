/** Which request a row of the recorded conversation belongs to. */

import type { KeeperChatTranscriptSlot } from '../../keeper-delivery-provenance'
import type { ChatTranscriptEntry } from './types'

export function operationReceiptId(
  entry: ChatTranscriptEntry,
  ...slots: readonly KeeperChatTranscriptSlot['kind'][]
): string | undefined {
  const provenance = entry.deliveryProvenance
  return provenance?.delivery_key.kind === 'operation' && slots.includes(provenance.transcript_slot.kind)
    ? provenance.delivery_key.operation_id
    : undefined
}

/** The request that the row ends, with an answer or without one. */
export function endedOperationId(entry: ChatTranscriptEntry): string | undefined {
  return operationReceiptId(entry, 'terminal_result', 'settled_failure')
}

/**
 * The turn that said the words of the row, when the Keeper said them before the
 * request stopped for an approval. The request goes on, so this is no receipt
 * of the request: its answer gets a row of its own.
 */
export function waitingWordsTurn(entry: ChatTranscriptEntry): string | undefined {
  const provenance = entry.deliveryProvenance
  return provenance?.delivery_key.kind === 'operation_native' && provenance.transcript_slot.kind === 'terminal_result'
    ? entry.turnRef
    : undefined
}

/** The request that the conversation has no end for: a question is stored when its turn starts, its end after it. */
export function unendedOperationId(entries: readonly ChatTranscriptEntry[]): string | undefined {
  for (let index = entries.length - 1; index >= 0; index -= 1) {
    const entry = entries[index]!
    if (endedOperationId(entry) !== undefined) return undefined
    const asked = operationReceiptId(entry, 'accepted_user')
    if (asked !== undefined) return asked
  }
  return undefined
}

/**
 * Returns true when the transcript already contains a persisted server receipt
 * (`terminal_result` or `settled_failure`) for `operationId`.
 */
export function hasSettledOperation(
  entries: readonly ChatTranscriptEntry[],
  operationId: string,
): boolean {
  return entries.some((entry) => endedOperationId(entry) === operationId)
}
