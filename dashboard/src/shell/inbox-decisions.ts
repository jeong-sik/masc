import { signal } from '@preact/signals-react'
import type { KeeperToolApprovalRow } from '../api/keeper-tool-approvals'
import { currentSessionEpoch, isEpochCurrent } from '../core/auth'
import type { InboxEntry, OpenInboxRequest, ToolApprovalWait } from '../workspaces/work/types'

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

// A decision recheck and a normal Inbox read display the same server rows.
export function inboxToolWaits(rows: readonly KeeperToolApprovalRow[]): ToolApprovalWait[] {
  const waits: ToolApprovalWait[] = []
  for (const row of rows) {
    if (!row.toolCallId) continue
    waits.push({
      approvalId: row.approvalId,
      toolCallId: row.toolCallId,
      keeper: row.keeper,
      tool: row.tool || 'tool',
      argsPreview: row.args || '{}',
      question: row.question,
      because: row.because || null,
      askedAt: row.askedAt,
      timeoutSec: row.timeoutSec,
      revision: row.revision,
      viewerCanAnswer: row.viewerCanAnswer,
    })
  }
  return waits
}

export const lastInboxRequest = signal<OpenInboxRequest | null>(null)
/** The null key is a mode or rule change. A tool whose reply is uncertain
 * remains locked until a list read started after that reply succeeds. */
type Phase = 'sending' | 'rechecking'
type Decisions = { readonly epoch: number; readonly phases: ReadonlyMap<string | null, Phase> }
export const inboxDecisions = signal<Decisions | null>(null)

export function toolDecisionPhase(item: ToolTarget): Phase | undefined {
  const current = inboxDecisions.value
  return current?.epoch === currentSessionEpoch() ? current.phases.get(toolDecisionTarget(item)) : undefined
}

/** Check and claim in the same turn, including presses before the next render. */
export function beginInboxDecision(epoch: number, key: string | null): boolean {
  if (!isEpochCurrent(epoch)) return false
  const current = inboxDecisions.peek()
  const phases = new Map(current?.epoch === epoch ? current.phases : [])
  if (phases.has(key)) return false
  phases.set(key, 'sending')
  inboxDecisions.value = { epoch, phases }
  return true
}

export function endInboxDecision(epoch: number, key: string | null): void {
  const current = inboxDecisions.peek()
  if (current?.epoch !== epoch || !isEpochCurrent(epoch) || current.phases.get(key) !== 'sending') return
  const phases = new Map(current.phases)
  phases.delete(key)
  inboxDecisions.value = phases.size ? { epoch, phases } : null
}

export function awaitToolRead(epoch: number, target: string): void {
  const current = inboxDecisions.peek()
  if (current?.epoch !== epoch || !isEpochCurrent(epoch) || current.phases.get(target) !== 'sending') return
  inboxDecisions.value = { epoch, phases: new Map(current.phases).set(target, 'rechecking') }
}

export function checkingToolDecisions(epoch: number): boolean {
  const current = inboxDecisions.peek()
  return current?.epoch === epoch && [...current.phases.values()].includes('rechecking')
}

/** The queue covers every tool. Never release another POST or a Gate change. */
export function finishToolReads(epoch: number): void {
  const current = inboxDecisions.peek()
  if (current?.epoch !== epoch || !isEpochCurrent(epoch)) return
  const phases = new Map(current.phases)
  for (const [target, phase] of phases) if (phase === 'rechecking') phases.delete(target)
  inboxDecisions.value = phases.size ? { epoch, phases } : null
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
