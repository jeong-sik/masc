import { describe, expect, it, vi } from 'vitest'
import {
  allKindsPage,
  BASE_AT_MS,
  CHANGE_WIRE_BY_KIND,
  HUMAN_AUTHOR,
  WEEK_MS,
  wireEntry,
  wirePage,
} from './changes.test-fixture'
import {
  changesPath,
  decodeChangesPage,
  decodeExternalIdentity,
  listChanges,
  type AccessChange,
} from './wire'

function jsonResp(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

/** The changes of `allKindsPage`, as the decoder is to read them. */
const EXPECTED_CHANGES: readonly AccessChange[] = [
  { kind: 'mode_changed', mode: 'fresh_bootstrap' },
  {
    kind: 'invite_issued',
    inviteId: 'inv-0001',
    role: 'member',
    expiresAtMs: BASE_AT_MS + WEEK_MS,
    permissionSetId: 'ps-0001',
  },
  { kind: 'invite_revoked', inviteId: 'inv-0001' },
  {
    kind: 'person_joined',
    userId: 'u-member-0001',
    identity: { provider: 'github', userId: 42 },
    through: { kind: 'invite', id: 'inv-0001' },
  },
  { kind: 'admin_granted', userId: 'u-member-0001' },
  { kind: 'admin_revoked', userId: 'u-member-0001', cause: 'operational' },
  { kind: 'person_disabled', userId: 'u-member-0001' },
  { kind: 'person_enabled', userId: 'u-member-0001' },
  { kind: 'person_deleted', userId: 'u-member-0001', identity: { provider: 'google', sub: 'sub-0001' } },
  {
    kind: 'allowlist_registered',
    registrationId: 'reg-0001',
    identity: { provider: 'github', userId: 7 },
    permissionSetId: null,
  },
  { kind: 'allowlist_removed', registrationId: 'reg-0001' },
  { kind: 'permission_set_created', permissionSetId: 'ps-0001' },
  { kind: 'permission_set_revised', permissionSetId: 'ps-0001' },
  { kind: 'permission_set_deleted', permissionSetId: 'ps-0001' },
  { kind: 'permission_set_attached', userId: 'u-member-0001', permissionSetId: 'ps-0001' },
  { kind: 'permission_set_detached', userId: 'u-member-0001' },
  { kind: 'permission_revoked', subject: { kind: 'session', id: 'sess-0001' } },
  { kind: 'block_cancelled', subject: { kind: 'keeper_conversation', owner: 'u-member-0001', id: 'conv-0001' } },
  { kind: 'session_ended', sessionId: 'sess-0002', userId: 'u-member-0001' },
  { kind: 'pat_revoked', patId: 'pat-0001', userId: 'u-member-0001' },
  { kind: 'recovery_recorded' },
]

/** One change decoded alone, inside a page of one entry. */
function decodeOne(change: Record<string, unknown>, author: Record<string, unknown> = HUMAN_AUTHOR) {
  const entry = decodeChangesPage(wirePage([wireEntry(5, change, author)])).changes[0]
  if (entry === undefined) throw new Error('the page lost its only entry')
  return entry
}

describe('GET /api/v1/auth/changes decoder', () => {
  it('reads a page with one change of each kind, newest first', () => {
    const total = CHANGE_WIRE_BY_KIND.length
    const page = decodeChangesPage(allKindsPage())
    expect(page.changes.map((entry) => entry.change)).toEqual(EXPECTED_CHANGES)
    expect(page.changes.map((entry) => entry.seq)).toEqual(Array.from({ length: total }, (_, i) => total - i))
    expect(page.changes[0]?.atMs).toBe(BASE_AT_MS - total * 60_000)
    expect(page.head).toEqual({ seq: total, hash: 'a1b2c3d4' })
    expect(page.more).toBe(false)
    expect(page.older).toBe(false)
  })

  it('reads the five kinds of author', () => {
    const authors = decodeChangesPage(allKindsPage()).changes.slice(0, 5).map((entry) => entry.author)
    expect(authors).toEqual([
      { kind: 'human', userId: 'u-author-0001' },
      { kind: 'service', serviceId: 'svc-bot-0001' },
      { kind: 'local_operator' },
      { kind: 'system_cron' },
      { kind: 'system_maintenance' },
    ])
  })

  it('reads more and older as the server sends them', () => {
    const page = decodeChangesPage(wirePage([wireEntry(3), wireEntry(2)], { more: true, older: true, head: { seq: 9, hash: '0badc0de' } }))
    expect(page.more).toBe(true)
    expect(page.older).toBe(true)
    expect(page.head).toEqual({ seq: 9, hash: '0badc0de' })
    expect(decodeChangesPage(wirePage([])).changes).toEqual([])
  })

  it('reads an identity with the decoder of the members list, so it keeps that decoder\'s refusals', () => {
    for (const identity of [
      { provider: 'github', user_id: 42 },
      { provider: 'google', sub: 'sub-0001' },
      { provider: 'local_operator' },
      { provider: 'some_future_provider', anything: 1 },
    ]) {
      const entry = decodeOne({
        kind: 'person_joined',
        user_id: 'u-1',
        identity,
        through: { kind: 'registration', id: 'reg-1' },
      })
      expect(entry.change).toEqual({
        kind: 'person_joined',
        userId: 'u-1',
        identity: decodeExternalIdentity(identity),
        through: { kind: 'registration', id: 'reg-1' },
      })
    }
    expect(() => decodeOne({
      kind: 'person_deleted',
      user_id: 'u-1',
      identity: { provider: 'github', user_id: 'not-a-number' },
    })).toThrow('Invalid GitHub user_id')
  })

  it('reads a role of an invite that is not an invite role of the Invites tab as a role this dashboard names', () => {
    const issued = (role: unknown) => decodeOne({ kind: 'invite_issued', invite_id: 'inv-9', role, expires_at_ms: BASE_AT_MS })
    expect(issued('player').change).toMatchObject({ kind: 'invite_issued', role: 'player' })
    expect(issued('admin').change).toMatchObject({ role: 'admin' })
    expect(issued('owner').change).toMatchObject({ role: 'unrecognised' })
  })

  it('reads a change kind it does not know as unrecognised, and keeps the rest of the page', () => {
    const page = decodeChangesPage(wirePage([
      wireEntry(3, { kind: 'quota_changed', whatever: 1 }),
      wireEntry(2),
    ]))
    expect(page.changes.map((entry) => entry.change.kind)).toEqual(['unrecognised', 'person_disabled'])
    expect(page.changes[0]?.change).toEqual({ kind: 'unrecognised' })
  })

  it('reads an author kind it does not know as unrecognised', () => {
    const entry = decodeOne({ kind: 'recovery_recorded' }, { kind: 'robot', robot_id: 'r-1' })
    expect(entry.author).toEqual({ kind: 'unrecognised' })
    expect(entry.change).toEqual({ kind: 'recovery_recorded' })
  })

  it('reads a subject kind it does not know as unrecognised, in both changes that name a subject', () => {
    for (const kind of ['permission_revoked', 'block_cancelled'] as const) {
      expect(decodeOne({ kind, subject: { kind: 'hologram', id: 'h-1' } }).change)
        .toEqual({ kind, subject: { kind: 'unrecognised' } })
    }
  })

  it('reads a mode, a cause and a way of joining it does not know as unrecognised, not as a refusal', () => {
    expect(decodeOne({ kind: 'mode_changed', mode: 'hibernate' }).change)
      .toEqual({ kind: 'mode_changed', mode: 'unrecognised' })
    expect(decodeOne({ kind: 'admin_revoked', user_id: 'u-1', cause: 'boredom' }).change)
      .toEqual({ kind: 'admin_revoked', userId: 'u-1', cause: 'unrecognised' })
    expect(decodeOne({
      kind: 'person_joined',
      user_id: 'u-1',
      identity: { provider: 'github', user_id: 1 },
      through: { kind: 'portal', id: 'p-1' },
    }).change).toMatchObject({ through: { kind: 'unrecognised' } })
  })

  it('throws on a structural violation: the shape is broken, not a value it does not know', () => {
    const noSeq = { at_ms: BASE_AT_MS, author: HUMAN_AUTHOR, change: { kind: 'recovery_recorded' } }
    expect(() => decodeChangesPage({ ...wirePage([]), changes: [noSeq] })).toThrow('Invalid change metadata')
    const noAt = { seq: 4, author: HUMAN_AUTHOR, change: { kind: 'recovery_recorded' } }
    expect(() => decodeChangesPage({ ...wirePage([]), changes: [noAt] })).toThrow('Invalid change metadata')
    expect(() => decodeChangesPage({ ...wirePage([]), changes: [wireEntry(4), wireEntry(4)] })).toThrow('Duplicate change seq: 4')
    expect(() => decodeChangesPage({ ...wirePage([]), changes: ['text'] })).toThrow('Invalid change row')
    expect(() => decodeChangesPage({ ...wirePage([]), changes: [{ seq: 4, at_ms: BASE_AT_MS, change: { kind: 'recovery_recorded' } }] }))
      .toThrow('Invalid change author')
    expect(() => decodeChangesPage({ ...wirePage([]), changes: [{ seq: 4, at_ms: BASE_AT_MS, author: HUMAN_AUTHOR }] }))
      .toThrow('Invalid change object')
    expect(() => decodeChangesPage({ ...wirePage([]), changes: [{ seq: 4, at_ms: BASE_AT_MS, author: HUMAN_AUTHOR, change: {} }] }))
      .toThrow('Change missing kind')
  })

  it('throws when a change it knows lacks a field, and when the page is not a page', () => {
    expect(() => decodeOne({ kind: 'admin_granted' })).toThrow('Invalid change admin_granted: missing user_id')
    expect(() => decodeOne({ kind: 'invite_issued', invite_id: 'inv-1', role: 'member' })).toThrow('expires_at_ms')
    expect(() => decodeOne({ kind: 'permission_revoked' })).toThrow('Invalid change subject')
    expect(() => decodeOne({ kind: 'permission_revoked', subject: { kind: 'session' } })).toThrow('missing id')
    expect(() => decodeOne({ kind: 'person_joined', user_id: 'u-1', identity: { provider: 'github', user_id: 1 } }))
      .toThrow('Invalid change through')
    expect(() => decodeOne({ kind: 'recovery_recorded' }, { kind: 'human' })).toThrow('missing user_id')
    expect(() => decodeChangesPage(null)).toThrow('Invalid changes payload')
    expect(() => decodeChangesPage({ ...wirePage([]), head: null })).toThrow('Invalid changes payload')
    expect(() => decodeChangesPage({ ...wirePage([]), head: { seq: 3 } })).toThrow('Invalid changes head')
    expect(() => decodeChangesPage({ ...wirePage([]), more: 'yes' })).toThrow('more and older must be booleans')
    expect(() => decodeChangesPage({ changes: [], head: { seq: 0, hash: 'a1b2c3d4' }, more: false })).toThrow('more and older')
  })
})

describe('GET /api/v1/auth/changes address', () => {
  it('asks for the newest page with no query, and for an older one with only before', () => {
    expect(changesPath()).toBe('/api/v1/auth/changes')
    expect(changesPath(41)).toBe('/api/v1/auth/changes?before=41')
    expect(changesPath(0)).toBe('/api/v1/auth/changes?before=0')
    expect(changesPath(41)).not.toContain('limit')
  })

  it('sends a read to that address and decodes the page', async () => {
    const fetchMock = vi.fn<typeof fetch>(async () => jsonResp(wirePage([wireEntry(7)])))
    const first = await listChanges(undefined, fetchMock)
    const second = await listChanges(7, fetchMock)
    expect(first.ok).toBe(true)
    expect(second.ok).toBe(true)
    expect(fetchMock.mock.calls.map(([input]) => String(input))).toEqual([
      '/api/v1/auth/changes',
      '/api/v1/auth/changes?before=7',
    ])
    expect(fetchMock.mock.calls.every(([, init]) => (init?.method ?? 'GET') === 'GET')).toBe(true)
    if (first.ok) expect(first.value.changes[0]?.seq).toBe(7)
  })

  it('answers an error, not a throw, when the server refuses', async () => {
    const fetchMock = vi.fn<typeof fetch>(async () => jsonResp({ error: 'the log is stopped' }, 503))
    const res = await listChanges(undefined, fetchMock)
    expect(res.ok).toBe(false)
    if (!res.ok) expect(res.error.message).toContain('the log is stopped')
  })
})
