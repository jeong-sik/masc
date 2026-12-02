/**
 * Keeper ownership and RBAC capability predicates (#55931, D4).
 *
 * Enforces strict fail-closed separation (`strict_parse_no_default`) between
 * Operator Keepers, Person Keepers, and Unknown/omitted ownership:
 * - Unknown or omitted ownership (`undefined` or `{ kind: 'unknown' }`)
 *   strictly fails closed (`false`) across all capability predicates for BOTH
 *   `Admin` and `Worker` sessions.
 * - Person Keeper private surfaces (memory, chat, history, traces, prompts,
 *   turns, tool-calls/results, approvals, asks) are strictly Owner-only
 *   (Admin DENIED when not the owner).
 * - Person Keeper operational sandbox telemetry & emergency shutdown allow
 *   Admin OR Owner.
 * - Operator Keeper member reads allow Admin + Worker (`canAccessMemberWorkspace`);
 *   admin mutations/secrets/memory/config/prompts allow Admin only (`canAccessAdmin`).
 * - Guest `player` and signed-out sessions fail closed everywhere.
 */

import {
  canAccessAdmin,
  canAccessMemberWorkspace,
  type AuthSession,
} from '../../core/auth'
import type { KeeperOwnership } from './types'

export type SignedInAccountSession = Extract<AuthSession, { readonly accountId: string }>

export function isSignedInAccountMember(session: AuthSession): session is SignedInAccountSession {
  return canAccessMemberWorkspace(session) && 'accountId' in session
}

export function sessionAccountId(session: AuthSession): string | null {
  return 'accountId' in session ? session.accountId : null
}

export function isOperatorKeeper(ownership?: KeeperOwnership): boolean {
  return ownership?.kind === 'operator'
}

export function isPersonKeeper(ownership?: KeeperOwnership): boolean {
  return ownership?.kind === 'person'
}

export function keeperOwnershipKey(ownership: KeeperOwnership | undefined): string {
  if (ownership === undefined) return 'undefined'
  switch (ownership.kind) {
    case 'operator':
      return 'operator'
    case 'person':
      return `person:${ownership.ownerAccountId}`
    case 'unknown':
      return 'unknown'
    default: {
      const _exhaustive: never = ownership
      void _exhaustive
      return 'unknown'
    }
  }
}

export function isPersonKeeperOwner(
  ownership: KeeperOwnership | undefined,
  session: AuthSession,
): boolean {
  if (!canAccessMemberWorkspace(session)) return false
  if (ownership?.kind !== 'person') return false
  if (!ownership.ownerAccountId) return false
  return sessionAccountId(session) === ownership.ownerAccountId
}

/**
 * Private reads & mutations: memory, raw traces, prompts, provider input,
 * tool-calls/tool-result, chat journal recovery, voice transcribe.
 * - Unknown / omitted ownership: DENIED (fail-closed for Admin and Worker).
 * - Person Keeper: Owner-only (Admin DENIED unless owner).
 * - Operator Keeper: Admin-only.
 */
export function canAccessKeeperPrivateContent(
  ownership: KeeperOwnership | undefined,
  session: AuthSession,
): boolean {
  if (!canAccessMemberWorkspace(session) || !ownership) return false
  switch (ownership.kind) {
    case 'operator':
      return canAccessAdmin(session)
    case 'person':
      return isPersonKeeperOwner(ownership, session)
    case 'unknown':
      return false
    default: {
      const _exhaustive: never = ownership
      void _exhaustive
      return false
    }
  }
}

/**
 * Chat, turn records, approvals/asks, and turn interrupt on a Keeper.
 * - Unknown / omitted ownership: DENIED (fail-closed for Admin and Worker).
 * - Person Keeper: Owner-only (Admin DENIED unless owner).
 * - Operator Keeper: Admin or Worker (`canAccessMemberWorkspace`).
 */
export function canAccessKeeperChat(
  ownership: KeeperOwnership | undefined,
  session: AuthSession,
): boolean {
  if (!canAccessMemberWorkspace(session) || !ownership) return false
  switch (ownership.kind) {
    case 'operator':
      return true
    case 'person':
      return isPersonKeeperOwner(ownership, session)
    case 'unknown':
      return false
    default: {
      const _exhaustive: never = ownership
      void _exhaustive
      return false
    }
  }
}

/**
 * Operational sandbox status & execute-output telemetry.
 * - Unknown / omitted ownership: DENIED (fail-closed for Admin and Worker).
 * - Person Keeper: Admin OR Owner.
 * - Operator Keeper: Admin or Worker (`canAccessMemberWorkspace`).
 */
export function canAccessKeeperSandbox(
  ownership: KeeperOwnership | undefined,
  session: AuthSession,
): boolean {
  if (!canAccessMemberWorkspace(session) || !ownership) return false
  switch (ownership.kind) {
    case 'operator':
      return true
    case 'person':
      return canAccessAdmin(session) || isPersonKeeperOwner(ownership, session)
    case 'unknown':
      return false
    default: {
      const _exhaustive: never = ownership
      void _exhaustive
      return false
    }
  }
}

/**
 * Emergency shutdown (`POST /api/v1/keepers/:k/shutdown`).
 * - Unknown / omitted ownership: DENIED (fail-closed for Admin and Worker).
 * - Person Keeper: Admin OR Owner.
 * - Operator Keeper: Admin-only.
 */
export function canShutdownKeeper(
  ownership: KeeperOwnership | undefined,
  session: AuthSession,
): boolean {
  if (!canAccessMemberWorkspace(session) || !ownership) return false
  switch (ownership.kind) {
    case 'operator':
      return canAccessAdmin(session)
    case 'person':
      return canAccessAdmin(session) || isPersonKeeperOwner(ownership, session)
    case 'unknown':
      return false
    default: {
      const _exhaustive: never = ownership
      void _exhaustive
      return false
    }
  }
}

/**
 * Operator Keeper lifecycle/config/secrets/OAuth/operator-note/Discord admin mutations.
 * - Unknown / omitted ownership: DENIED (fail-closed).
 * - Person Keeper: DENIED (configured by owner in Personal Keepers scope).
 * - Operator Keeper: Admin-only.
 */
export function canAdminOperatorKeeper(
  ownership: KeeperOwnership | undefined,
  session: AuthSession,
): boolean {
  if (!ownership) return false
  switch (ownership.kind) {
    case 'operator':
      return canAccessAdmin(session)
    case 'person':
    case 'unknown':
      return false
    default: {
      const _exhaustive: never = ownership
      void _exhaustive
      return false
    }
  }
}
