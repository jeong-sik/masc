import { describe, expect, it, vi } from 'vitest'
import { bumpSessionEpoch } from '../../core/auth'
import { ok } from '../../lib/result'
import { groupIdFrom, moveKeeperToGroup, type GroupMoveTransport } from './keeper-group-moves'

type SetGroup = GroupMoveTransport['setKeeperGroup']

const missing = ok({ kind: 'group_not_found' as const, reason: 'no such group' })
const moved = (keeperName: string, groupId: string | null) => ok({ kind: 'updated' as const, keeperName, groupId })
const created = (groupId: string) => ok({ kind: 'created' as const, groupId })

describe('moveKeeperToGroup', () => {
  it('puts a Keeper in a group or in none, and creates nothing for that', async () => {
    const setKeeperGroup = vi.fn<SetGroup>(async (keeper, group) => moved(keeper, group))
    const createKeeperGroup = vi.fn()
    await expect(moveKeeperToGroup('ada', { kind: 'existing', group: 'ops' }, { setKeeperGroup, createKeeperGroup })).resolves.toEqual({
      ok: true, saved: { kind: 'updated', keeperName: 'ada', groupId: 'ops' },
    })
    await expect(moveKeeperToGroup('ada', { kind: 'existing', group: null }, { setKeeperGroup, createKeeperGroup })).resolves.toEqual({
      ok: true, saved: { kind: 'updated', keeperName: 'ada', groupId: null },
    })
    expect(setKeeperGroup.mock.calls).toEqual([['ada', 'ops'], ['ada', null]])
    expect(createKeeperGroup).not.toHaveBeenCalled()
  })

  it('creates a group the server does not have, then puts the Keeper in it', async () => {
    const setKeeperGroup = vi.fn<SetGroup>()
      .mockResolvedValueOnce(missing)
      .mockResolvedValueOnce(moved('ada', 'review'))
    const createKeeperGroup = vi.fn(async (id: string) => created(id))
    await expect(moveKeeperToGroup('ada', { kind: 'findOrCreate', group: 'review' }, { setKeeperGroup, createKeeperGroup })).resolves.toEqual({
      ok: true, saved: { kind: 'updated', keeperName: 'ada', groupId: 'review' },
    })
    expect(createKeeperGroup).toHaveBeenCalledExactlyOnceWith('review')
    expect(setKeeperGroup).toHaveBeenCalledTimes(2)
  })

  it('says why, and moves nobody, when the group is not created', async () => {
    const setKeeperGroup = vi.fn<SetGroup>(async () => missing)
    const createKeeperGroup = vi.fn(async () => ok({ kind: 'validation_failure' as const, reason: 'admin only' }))
    await expect(moveKeeperToGroup('ada', { kind: 'findOrCreate', group: 'review' }, { setKeeperGroup, createKeeperGroup }))
      .resolves.toEqual({ ok: false, reason: expect.stringContaining('admin only') })
    expect(setKeeperGroup).toHaveBeenCalledTimes(1)
  })

  it('does not recreate a group removed after a move was started', async () => {
    const setKeeperGroup = vi.fn<SetGroup>(async () => missing)
    const createKeeperGroup = vi.fn()
    await expect(moveKeeperToGroup('ada', { kind: 'existing', group: 'ops' }, { setKeeperGroup, createKeeperGroup }))
      .resolves.toEqual({ ok: false, reason: 'no such group' })
    expect(createKeeperGroup).not.toHaveBeenCalled()
  })

  it('never continues a group creation under a different session', async () => {
    const setKeeperGroup = vi.fn<SetGroup>(async () => missing)
    const createKeeperGroup = vi.fn(async () => {
      bumpSessionEpoch()
      return created('new-team')
    })
    await expect(moveKeeperToGroup('ada', { kind: 'findOrCreate', group: 'new-team' }, { setKeeperGroup, createKeeperGroup }))
      .resolves.toMatchObject({ ok: false })
    expect(setKeeperGroup).toHaveBeenCalledTimes(1)
  })

  it('says why the server refused a move, and creates no group for it', async () => {
    const setKeeperGroup = vi.fn<SetGroup>(async () => ok({ kind: 'validation_failure' as const, reason: 'not a slug' }))
    const createKeeperGroup = vi.fn()
    await expect(moveKeeperToGroup('ada', { kind: 'existing', group: 'ops' }, { setKeeperGroup, createKeeperGroup })).resolves.toEqual({ ok: false, reason: 'not a slug' })
    expect(createKeeperGroup).not.toHaveBeenCalled()
  })
})

describe('groupIdFrom', () => {
  it('reads typed words as an id', () => {
    expect(groupIdFrom('  Night   Shift ')).toBe('night-shift')
  })
})
