import { signal } from '@preact/signals-react'
import { resolveWorkspaceUrl, sessionEpoch, workspaceTargets } from '../../core/auth'
import type { followKind, Operation, replanKind, replanScope } from './addon-workshop-contract'
import type { RevisionSource } from './addon-workshop-journal'
import type { WorkshopOffer } from './addon-workshop-model'

export const workshopActions = '/api/v1/lane-addons/actions'
export interface FollowUpRequest {
  instance_id: string
  expected_incarnation: string
  request_id: string
  action: { run: string; expected_seq: number } & ({
    kind: typeof followKind
    operation: Operation
    note?: string
    confirm: WorkshopOffer['scope'] | 'confirm_action'
  } | {
    kind: typeof replanKind
    note: string
    confirm: typeof replanScope
  })
}
export type FollowUpState = 'sending' | 'queued' | 'running' | 'unverified' | 'unknown' | 'confirmed' | 'rejected'
export interface Ticket {
  owner: string
  request: FollowUpRequest
  state: FollowUpState
  askKey: string | undefined
  sources: readonly RevisionSource[]
}
export const receipts = signal<ReadonlyMap<string, Ticket>>(new Map())
const reset = () => { receipts.value = new Map() }
sessionEpoch.subscribe(reset)
let endpoint = resolveWorkspaceUrl(workshopActions)
workspaceTargets.subscribe(() => {
  const next = resolveWorkspaceUrl(workshopActions)
  if (next !== endpoint) { endpoint = next; reset() }
})

/** A receipt outlives the workshop tab. Only a fresh read that began after
 *  the request can confirm that another instance now serves the same Ask.
 *  Missing rows, retiring workers and earlier responses cannot release it. */
export function retireReplacedDecisions(before: ReadonlyMap<string, Ticket>, serving: ReadonlyMap<string, string>) {
  const current = receipts.peek()
  const next = new Map(current)
  for (const [id, ticket] of before) {
    if (ticket.askKey === undefined || current.get(id)?.request !== ticket.request) continue
    const instance = serving.get(ticket.askKey)
    if (instance !== undefined && instance !== ticket.request.instance_id) next.delete(id)
  }
  if (next.size !== current.size) receipts.value = next
}

/** The shell can reopen the same question while the workshop is unmounted. */
export function decisionPending(askKey: string): boolean {
  for (const ticket of receipts.value.values()) {
    if (ticket.askKey === askKey && ticket.state !== 'rejected') return true
  }
  return false
}
