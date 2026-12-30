/** A purge may outlive the header that submitted it. Reconcile the drafts
 * from that click when a later read of deletion records confirms cleanup. */

import { signal } from '@preact/signals-react'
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
const uncertain = new Set<string>()
export const deletionRequests = signal<readonly { keeper: string; operation: string | null }[]>([])
export const deletionRevision = signal(0)

function updateRequests() {
  deletionRequests.value = [
    ...[...pending.values()].map(({ receipt }) => ({ keeper: receipt.keeper_name, operation: receipt.operation_id })),
    ...[...uncertain].map(keeper => ({ keeper, operation: null })),
  ]
}

sessionEpoch.subscribe(() => {
  pending.clear()
  uncertain.clear()
  updateRequests()
})

export function unconfirmedDeletion(keeper: string): void {
  uncertain.add(keeper)
  updateRequests()
  deletionRevision.value++
}

export function dismissUnconfirmedDeletion(keeper: string): void {
  uncertain.delete(keeper)
  updateRequests()
}

export function captureDeletionDrafts(keeper: string, scope: string | null, epoch: number) {
  const forgetDraft = captureDraftForDeletion(scope)
  const edits = keeperEdits(keeper)
  return (receipt: KeeperPurgeResponse) => {
    if (!isEpochCurrent(epoch) || receipt.keeper_name !== keeper) return
    const key = JSON.stringify([keeper, receipt.operation_kind, receipt.operation_id])
    uncertain.delete(keeper)
    if (!pending.has(key)) pending.set(key, {
      receipt,
      forget: () => {
        if (!isEpochCurrent(epoch)) return
        forgetDraft()
        forgetKeeperEdits(keeper, edits)
      },
    })
    updateRequests()
    deletionRevision.value++
  }
}

export function reconcileDeletionDrafts(epoch: number, inventory: KeeperDeletionInventory): string[] {
  if (!isEpochCurrent(epoch)) return []
  const completed: string[] = []
  const before = pending.size
  for (const [key, item] of pending) {
    const record = keeperDeletionStatus(inventory, item.receipt)
    if (!record) continue
    if (record.completed) {
      pending.delete(key)
      item.forget()
      completed.push(item.receipt.keeper_name)
    } else if (record.phase === 'superseded') {
      pending.delete(key)
    }
  }
  if (pending.size !== before) updateRequests()
  return completed
}
