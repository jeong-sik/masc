import { signal } from '@preact/signals-react'
import type { KeeperToolApprovalRow } from '../api/keeper-tool-approvals'
import { currentSessionEpoch, isEpochCurrent } from '../core/auth'
import type { InboxEntry, OpenInboxRequest } from '../workspaces/work/types'

/** A tool approval can be answered above the page, from chat or in the Inbox.
 * The address identifies the row. A decision belongs to one revision of its call. */
type ToolTarget = Pick<KeeperToolApprovalRow, 'keeper' | 'toolCallId' | 'approvalId' | 'revision'>
export const INBOX_TOOL_APPROVALS_KEY = 'work:inbox:tool-approvals'

export function toolDecisionTarget(item: ToolTarget): string {
  return JSON.stringify([item.keeper, item.toolCallId, item.approvalId, item.revision])
}

export function matchesToolDecision(workspaceId: string, target: string) {
  return (row: ToolTarget & { readonly workspaceId: string }) =>
    row.workspaceId === workspaceId && toolDecisionTarget(row) === target
}

export function decisionTarget(entry: InboxEntry): string {
  return entry.kind === 'tool_approval' ? toolDecisionTarget(entry.item) : entry.key
}

export const lastInboxRequest = signal<OpenInboxRequest | null>(null)
/** Null is an approval mode or rule change. A change of session retires every pending decision. */
type Pending = { readonly epoch: number; readonly keys: ReadonlySet<string | null> }
export const sendingInboxDecisions = signal<Pending | null>(null)

export function sendingToolDecision(item: ToolTarget): boolean {
  const current = sendingInboxDecisions.value
  return current?.epoch === currentSessionEpoch() && current.keys.has(toolDecisionTarget(item))
}

/** Check and claim in the same turn, including presses before the next render. */
export function beginInboxDecision(epoch: number, key: string | null): boolean {
  if (!isEpochCurrent(epoch)) return false
  const current = sendingInboxDecisions.peek()
  const keys = new Set(current?.epoch === epoch ? current.keys : [])
  if (keys.has(key)) return false
  keys.add(key)
  sendingInboxDecisions.value = { epoch, keys }
  return true
}

export function endInboxDecision(epoch: number, key: string | null): void {
  const current = sendingInboxDecisions.peek()
  if (current?.epoch !== epoch || !isEpochCurrent(epoch)) return
  const keys = new Set(current.keys)
  keys.delete(key)
  sendingInboxDecisions.value = keys.size ? { epoch, keys } : null
}

type Reader = (target: string, source: 'inbox' | 'shell') => void
const readers = new Set<{ epoch: number; read: Reader }>()

export function watchInboxReceipts(epoch: number, read: Reader): () => void {
  const reader = { epoch, read }
  readers.add(reader)
  return () => { readers.delete(reader) }
}

/** Only a confirmed decision advances a reader. Never retain a receipt for a future visit. */
export function deliverInboxReceipt(epoch: number, target: string, source: 'inbox' | 'shell'): void {
  if (!isEpochCurrent(epoch)) return
  const left = lastInboxRequest.peek()
  if (left?.epoch === epoch && decisionTarget(left.entry) === target) lastInboxRequest.value = null
  for (const reader of [...readers]) {
    if (reader.epoch === epoch) reader.read(target, source)
  }
}
