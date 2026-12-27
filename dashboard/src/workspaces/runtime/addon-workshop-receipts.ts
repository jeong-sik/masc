import { signal } from '@preact/signals-react'
import { resolveWorkspaceUrl, sessionEpoch, workspaceTargets } from '../../core/auth'
import type { followKind, Operation } from './addon-workshop-contract'
import type { RevisionSource } from './addon-workshop-journal'
import type { WorkshopOffer } from './addon-workshop-model'

export const workshopActions = '/api/v1/lane-addons/actions'
export interface FollowUpRequest {
  instance_id: string
  expected_incarnation: string
  request_id: string
  action: {
    kind: typeof followKind
    run: string
    expected_seq: number
    operation: Operation
    note?: string
    confirm: WorkshopOffer['scope'] | 'confirm_action'
  }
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

// An accepted revision can still leave its old question in the list until
// the worker reports the new sequence. Only a refusal releases it earlier.
export function blocksAnswer(ticket: Ticket | undefined): boolean {
  return ticket !== undefined && ticket.state !== 'rejected'
}

/** The shell can reopen the same question while the workshop is unmounted. */
export function decisionPending(askKey: string): boolean {
  for (const ticket of receipts.value.values()) {
    if (ticket.askKey === askKey && blocksAnswer(ticket)) return true
  }
  return false
}
