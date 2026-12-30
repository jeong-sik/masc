import { describe, expect, it } from 'vitest'
import { heldGuestStatus, slackGuestStatus } from './slack-guests-status'
import type { SlackGuestGrant, SlackGuests } from './slack-guests-wire'

const account = { teamId: 'T0', slackUserId: 'U0' }
const grant: SlackGuestGrant = { ...account, grantId: 'g', displayName: null, letInAtMs: 1, revocationPending: false }
const base: SlackGuests = {
  owner: { state: 'active', ...account }, guestPath: { state: 'open', asks: [], reviewed: true },
  formerGuests: [], formerGuestCount: 0, grants: [], invitations: [],
}

describe('slackGuestStatus', () => {
  it('counts only active guests who are not pending revocation', () => {
    const status = slackGuestStatus({ ...base, grants: [grant, { ...grant, grantId: 'h', revocationPending: true }] })
    expect(status.tone).toBe('ok')
    expect(status.now).toContain('1명')
    expect(status.next).toBeNull()
  })

  it('requires next action when an owner is unregistered and includes former guest count', () => {
    const status = slackGuestStatus({ ...base, owner: { state: 'unregistered' }, guestPath: null, formerGuestCount: 3 })
    const ownerOnly = slackGuestStatus(base)
    const withGuest = slackGuestStatus({ ...base, grants: [grant] })
    expect(status.tone).toBe('warn')
    expect(status.now).not.toBe(ownerOnly.now)
    expect(status.now).not.toBe(withGuest.now)
    expect(status.next).toContain('3명')
  })

  it('includes former guest count once the owner is registered', () => {
    expect(slackGuestStatus({ ...base, formerGuestCount: 2 }).next).toContain('2명')
  })

  it('names the unreadable file before anything else', () => {
    const open = slackGuestStatus({ ...base, grants: [grant] })
    const status = slackGuestStatus({
      ...base, grants: [grant], formerGuestCount: 2,
      guestPath: { state: 'unreadable', files: [{ patch: 'slack-guests', reason: 'invalid_schema' }] },
    })
    expect(status.tone).toBe('warn')
    expect(status.now).toBe(slackGuestStatus(base).now)
    expect(status.now).not.toBe(open.now)
    expect(status.next).toContain('slack-guests')
  })

  it.each(['off', 'writer_filtered', 'not_vouched'] as const)('names the patch when the path is %s', state => {
    const open = slackGuestStatus({ ...base, grants: [grant] })
    const status = slackGuestStatus({ ...base, grants: [grant], guestPath: { state, patchId: 'guests' } })
    expect(status.tone).toBe('warn')
    expect(status.now).toBe(slackGuestStatus(base).now)
    expect(status.now).not.toBe(open.now)
    expect(status.next).toContain('guests')
  })

  it('warns with a recovery step when the path is missing and current guests have grants', () => {
    const open = slackGuestStatus({ ...base, grants: [grant] })
    const withGrants = slackGuestStatus({ ...base, grants: [grant], guestPath: { state: 'not_wired' } })
    const withoutGrants = slackGuestStatus({ ...base, guestPath: { state: 'not_wired' } })
    expect(withGrants.tone).toBe('warn')
    expect(withGrants.now).toBe(slackGuestStatus(base).now)
    expect(withGrants.now).not.toBe(open.now)
    expect(withGrants.next).not.toBeNull()
    expect(withoutGrants.next).not.toBeNull()
    expect(withGrants.next).not.toBe(withoutGrants.next)
  })
})

describe('heldGuestStatus', () => {
  const invited: SlackGuests = { ...base, grants: [grant] }

  it('takes the place of a working status while approvals wait', () => {
    expect(slackGuestStatus(invited).tone).toBe('ok')
    const status = heldGuestStatus(invited, 2)
    expect(status?.tone).toBe('warn')
    expect(status?.now).toContain('2건')
    expect(status?.next).toContain('1명')
  })

  it.each<[string, SlackGuests, number]>([
    ['nothing waits', invited, 0],
    ['nobody is invited', base, 1],
    ['the only guest is being removed', { ...base, grants: [{ ...grant, revocationPending: true }] }, 1],
    ['the path is shut, which is the first thing to fix', { ...invited, guestPath: { state: 'off', patchId: 'guests' } }, 1],
    ['the owner has to register again', { ...invited, owner: { state: 'suspended' }, guestPath: null }, 1],
  ])('leaves the ordinary status when %s', (_when, guests, waiting) => {
    expect(heldGuestStatus(guests, waiting)).toBeNull()
  })
})
