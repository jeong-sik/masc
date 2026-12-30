/** A purge may outlive the header that submitted it. Reconcile the drafts
 * from that click when a later read of deletion records confirms cleanup. */

import {
  keeperDeletionStatus,
  type KeeperDeletionInventory,
  type KeeperPurgeResponse,
} from '../../api/keeper-deletions'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import { captureDraftForDeletion } from './keeper-chat-draft'
import { forgetKeeperEdits, keeperEdits } from './keeper-config-edits'

interface PendingDeletion {
  receipt: KeeperPurgeResponse
  forget: () => void
}

const pending = new Map<string, PendingDeletion>()
sessionEpoch.subscribe(() => pending.clear())

export function captureDeletionDrafts(keeper: string, scope: string | null, epoch: number) {
  const forgetDraft = captureDraftForDeletion(scope)
  const edits = keeperEdits(keeper)
  return (receipt: KeeperPurgeResponse) => {
    if (!isEpochCurrent(epoch) || receipt.keeper_name !== keeper) return
    const key = JSON.stringify([keeper, receipt.operation_kind, receipt.operation_id])
    if (pending.has(key)) return
    pending.set(key, {
      receipt,
      forget: () => {
        if (!isEpochCurrent(epoch)) return
        forgetDraft()
        forgetKeeperEdits(keeper, edits)
      },
    })
  }
}

export function reconcileDeletionDrafts(epoch: number, inventory: KeeperDeletionInventory): void {
  if (!isEpochCurrent(epoch)) return
  for (const [key, item] of pending) {
    const record = keeperDeletionStatus(inventory, item.receipt)
    if (!record) continue
    if (record.completed) {
      pending.delete(key)
      item.forget()
    } else if (record.phase === 'superseded') {
      pending.delete(key)
    }
  }
}
