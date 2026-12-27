import { describe, expect, it } from 'vitest'
import type { AccessChange } from './wire'
import { changeRefs } from './words'

const AT = 1_790_000_000_000
const GITHUB = { provider: 'github', userId: 42 } as const
const GOOGLE = { provider: 'google', sub: 'sub-0001' } as const

/** A change and the IDs its row puts beside the sentence, in that order. */
const CASES: readonly (readonly [AccessChange, readonly string[]])[] = [
  [{ kind: 'mode_changed', mode: 'fresh_bootstrap' }, []],
  [{ kind: 'invite_issued', inviteId: 'inv-1', role: 'admin', expiresAtMs: AT, permissionSetId: null }, ['inv-1']],
  [{ kind: 'invite_issued', inviteId: 'inv-1', role: 'member', expiresAtMs: AT, permissionSetId: 'ps-1' }, ['inv-1', 'ps-1']],
  [{ kind: 'invite_revoked', inviteId: 'inv-1' }, ['inv-1']],
  // The invite or the registration a person joined through is not listed, only the person.
  [{ kind: 'person_joined', userId: 'u-1', identity: GITHUB, through: { kind: 'invite', id: 'inv-1' } }, ['u-1']],
  [{ kind: 'person_joined', userId: 'u-1', identity: GOOGLE, through: { kind: 'registration', id: 'reg-1' } }, ['u-1']],
  [{ kind: 'admin_granted', userId: 'u-1' }, ['u-1']],
  [{ kind: 'admin_revoked', userId: 'u-1', cause: 'operational' }, ['u-1']],
  [{ kind: 'person_disabled', userId: 'u-1' }, ['u-1']],
  [{ kind: 'person_enabled', userId: 'u-1' }, ['u-1']],
  [{ kind: 'person_deleted', userId: 'u-1', identity: GITHUB }, ['u-1']],
  [{ kind: 'allowlist_registered', registrationId: 'reg-1', identity: GOOGLE, permissionSetId: null }, ['reg-1']],
  [{ kind: 'allowlist_registered', registrationId: 'reg-1', identity: GOOGLE, permissionSetId: 'ps-1' }, ['reg-1', 'ps-1']],
  [{ kind: 'allowlist_removed', registrationId: 'reg-1' }, ['reg-1']],
  [{ kind: 'permission_set_created', permissionSetId: 'ps-1' }, ['ps-1']],
  [{ kind: 'permission_set_revised', permissionSetId: 'ps-1' }, ['ps-1']],
  [{ kind: 'permission_set_deleted', permissionSetId: 'ps-1' }, ['ps-1']],
  [{ kind: 'permission_set_attached', userId: 'u-1', permissionSetId: 'ps-1' }, ['u-1', 'ps-1']],
  [{ kind: 'permission_set_detached', userId: 'u-1' }, ['u-1']],
  [{ kind: 'permission_revoked', subject: { kind: 'session', id: 'sess-1' } }, ['sess-1']],
  [{ kind: 'permission_revoked', subject: { kind: 'unrecognised' } }, []],
  [{ kind: 'block_cancelled', subject: { kind: 'pat', id: 'pat-1' } }, ['pat-1']],
  [{ kind: 'block_cancelled', subject: { kind: 'keeper_conversation', owner: 'u-1', id: 'conv-1' } }, ['u-1', 'conv-1']],
  [{ kind: 'block_cancelled', subject: { kind: 'unrecognised' } }, []],
  [{ kind: 'session_ended', sessionId: 'sess-2', userId: 'u-1' }, ['u-1', 'sess-2']],
  [{ kind: 'pat_revoked', patId: 'pat-2', userId: 'u-1' }, ['u-1', 'pat-2']],
  [{ kind: 'recovery_recorded' }, []],
  [{ kind: 'unrecognised' }, []],
]

describe('Account activity log IDs', () => {
  it.each(CASES)('lists the IDs %j is about', (change, ids) => {
    expect(changeRefs(change).map((ref) => ref.id)).toEqual(ids)
  })
})
