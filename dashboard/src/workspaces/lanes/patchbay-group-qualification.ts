/**
 * Whether a Keeper holds the services a group asks its members to be connected to (RFC #59499 D2).
 *
 * The group names the services in its file (`[requires].identity`, read as `PatchbayGroup.requiredIdentities`).
 * The Keeper's attachments come from `Query.keeperIdentityConnections`, the read the Keepers roster draws its
 * marks from. Nothing here refuses anything: the rack shows the answer beside the member and orders the Keepers
 * an operator can seat, and the operator decides.
 *
 * What is not known is not counted as missing. A read that failed, or one that does not name the Keeper, or a
 * service whose state does not read, makes the answer "unread", never "short".
 */

import type { Observed } from '../../core/resource-cache'
import type { KeeperIdentityConnections } from '../keepers/keeper-identity-connections'

export interface MissingService {
  readonly providerId: string
  /** Attached, and an operator switched it off for this Keeper. Not attached at all when false. */
  readonly switchedOff: boolean
}

export type MemberQualification =
  /** The group asks for nothing, or the first read is not in yet: there is nothing to draw. */
  | { readonly kind: 'silent' }
  | { readonly kind: 'qualified' }
  /** Services the Keeper is not attached to, or that are switched off for it, in the group's order. */
  | { readonly kind: 'short'; readonly missing: readonly MissingService[] }
  /** The attachments could not be read, so the Keeper is counted neither as qualified nor as short. */
  | { readonly kind: 'unread' }

const SILENT: MemberQualification = { kind: 'silent' }
const QUALIFIED: MemberQualification = { kind: 'qualified' }
const UNREAD: MemberQualification = { kind: 'unread' }

export function memberQualification(
  required: readonly string[],
  read: Observed<KeeperIdentityConnections>,
  keeperName: string,
): MemberQualification {
  if (required.length === 0) return SILENT
  switch (read.kind) {
    case 'loading':
      return SILENT
    case 'absent':
    case 'unreported':
    case 'failed':
      return UNREAD
    case 'value':
      break
  }
  const connections = read.data.byKeeper.get(keeperName)
  if (connections === undefined) return UNREAD
  const missing: MissingService[] = []
  let unreadable = false
  for (const providerId of required) {
    const connection = connections.find((c) => c.providerId === providerId)
    if (connection === undefined) {
      missing.push({ providerId, switchedOff: false })
      continue
    }
    switch (connection.state.kind) {
      case 'on':
        break
      case 'off':
        missing.push({ providerId, switchedOff: true })
        break
      case 'unreadable':
        unreadable = true
        break
    }
  }
  if (missing.length > 0) return { kind: 'short', missing }
  return unreadable ? UNREAD : QUALIFIED
}

/** The note the rack writes beside a member, or null when there is nothing to say. */
export function qualificationNote(qualification: MemberQualification): string | null {
  switch (qualification.kind) {
    case 'silent':
    case 'qualified':
      return null
    case 'unread':
      return '자격 읽지 못함'
    case 'short':
      return `자격 모자람 · ${qualification.missing
        .map((service) => (service.switchedOff ? `${service.providerId}(꺼짐)` : service.providerId))
        .join(', ')}`
  }
}

/** Seating order: Keepers that hold every service first, then the ones not read, then the short ones. */
export function qualificationRank(qualification: MemberQualification): number {
  switch (qualification.kind) {
    case 'silent':
    case 'qualified':
      return 0
    case 'unread':
      return 1
    case 'short':
      return 2
  }
}
