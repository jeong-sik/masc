import { describe, expect, it } from 'vitest'
import { rejectReasonCode } from '../../../patchbay/patchbay-model'
import { DESK, desk, DRAFT, FILED, flow, inbox, line, ownedBy, TEAM_ALL } from './lane-desk.test-fixture'

const from = (id: string) => ({ kind: 'flow', id } as const)
const ONE = [line('one', DRAFT, inbox('lee'))]

describe('a line that cannot be laid', () => {
  it('is one that is there, that the server would not take, or that has nothing to carry', () => {
    const { moves } = desk([
      flow('a', ONE),
      flow('protected', [line('one', FILED, inbox('lee'))], { operatorAuthority: true, access: { editable: false, deletable: false, owner: null } }),
      flow('empty', []),
      flow('mention', [line('one', 'keeper:lee.out.owner_mention', inbox('lee'))], { operatorAuthority: true, access: { editable: false, deletable: false, owner: null } }),
      flow('timed', [line('one', 'schedule:morning.out.tick', inbox('lee'))]),
    ], { isAdmin: false })
    expect(moves.refusal(from('a'), 'lee')).not.toBeNull()
    expect(moves.refusal(from('a'), 'kim')).toBeNull()
    for (const id of ['protected', 'empty', 'mention', 'timed', 'gone']) expect(moves.refusal(from(id), 'kim')).not.toBeNull()
    expect(desk([flow('a', ONE)], { canWrite: false }).moves.refusal(from('a'), 'kim')).not.toBeNull()
  })

  it('prioritizes the direct duplicate across refused events and never writes the patch', () => {
    const same = line('same', FILED, inbox('kim'))
    for (const cables of [[...ONE, same], [same, ...ONE]]) {
      const { moves, savePatch, said } = desk([flow('a', cables), flow('peer', [line('other', DRAFT, TEAM_ALL)])])
      expect(moves.refusal(from('a'), 'kim')).toBe(rejectReasonCode('duplicate_cable'))
      moves.connect(from('a'), 'kim')
      expect(said()).toMatchObject({ tone: 'refused', text: rejectReasonCode('duplicate_cable') })
      expect(savePatch).not.toHaveBeenCalled()
    }
  })

  it('follows the flows that are read', async () => {
    const { moves, write, reread } = desk([flow('a', ONE)])
    expect(moves.refusal(from('a'), 'kim')).toBeNull()
    write(flow('a', [line('one', DRAFT, inbox('kim'))]))
    await reread()
    expect(moves.refusal(from('a'), 'kim')).not.toBeNull()
  })
})

describe('a flow the reader may not change', () => {
  it('is refused before anything is saved, for every Keeper and every move', () => {
    const { moves, savePatch } = desk([
      flow('theirs', ONE, ownedBy('you')), flow('mine', [line('one', FILED, inbox('lee'))], ownedBy('me')),
      flow('locked', [line('one', FILED, inbox('lee'))], { access: { editable: false, deletable: true, owner: null } }),
      flow('unread', [line('one', FILED, inbox('lee'))], { access: undefined }),
    ])
    for (const id of ['theirs', 'locked', 'unread']) {
      expect(moves.refusal(from(id), 'kim')).not.toBeNull()
      moves.connect(from(id), 'kim')
      moves.move(id, 'keeper:lee', 'kim')
      moves.unplug(id, DESK, 'keeper:lee')
      moves.switchFlow(id, false)
      expect(moves.words.peek().at(-1)?.tone).toBe('refused')
    }
    expect(savePatch).not.toHaveBeenCalled()
    expect(moves.refusal(from('mine'), 'kim')).toBeNull()
  })
})

describe('whose Keeper a flow reaches', () => {
  const owners = { kim: 'me', min: 'you' }
  const flows = [
    flow('shared', ONE), flow('operator', [line('one', FILED, inbox('lee'))], { operatorAuthority: true }),
    flow('mine', [line('one', 'domain:tasks.out.task_done', inbox('lee'))], ownedBy('me')),
  ]

  it('is asked as the server asks it, for each kind of flow', () => {
    const { moves } = desk(flows, { owners })
    const reached = (id: string) => ['kim', 'min', 'park'].filter((keeper) => moves.refusal(from(id), keeper) === null)
    expect(reached('shared')).toEqual(['park'])
    expect(reached('operator')).toEqual(['kim', 'min', 'park'])
    expect(reached('mine')).toEqual(['kim', 'park'])
  })

  it('counts a new flow as the reader\'s own, and as shared when an admin makes it', () => {
    const sender = { kind: 'sender', key: DESK } as const
    const person = desk([], { isAdmin: false, owners }).moves
    expect(person.refusal(sender, 'kim')).toBeNull()
    expect(person.refusal(sender, 'min')).not.toBeNull()
    expect(desk([], { isAdmin: true, owners }).moves.refusal(sender, 'kim')).not.toBeNull()
  })
})

describe('a second line for the same event', () => {
  it('is refused for a member that a group brings it to, whether that line is here or in another flow that is on', () => {
    const to = (more = {}) => [line('one', DRAFT, TEAM_ALL, more)]
    const { moves } = desk([flow('here', to()), flow('beside', ONE)])
    for (const id of ['here', 'beside']) {
      expect(moves.refusal(from(id), 'kim')).not.toBeNull()
      expect(moves.refusal(from(id), 'min')).not.toBeNull()
      expect(moves.refusal(from(id), 'park')).toBeNull()
    }
    expect(desk([flow('off', to(), { enabled: false }), flow('beside', ONE)]).moves.refusal(from('beside'), 'kim')).toBeNull()
  })

  it('does not save an extra delivery through an explicitly open broadcast gate', () => {
    const { moves, savePatch } = desk([flow('a', [line('one', DRAFT, TEAM_ALL, { gate: 'true' })])])
    moves.connect(from('a'), 'kim')
    expect(moves.refusal(from('a'), 'kim')).not.toBeNull()
    expect(moves.laying.peek()).toEqual([])
    expect(savePatch).not.toHaveBeenCalled()
  })

  it('is free where the group does not reach the member each time', () => {
    const lines = [
      ...['dispatch_one', 'route_owner', 'quorum:2'].map((way) => line('one', DRAFT, `group:team.in.${way}`)),
      line('one', DRAFT, TEAM_ALL, { whenFilter: 'has_ref:task' }), line('one', DRAFT, TEAM_ALL, { gate: 'approval_clear' }),
      line('one', 'domain:tasks.out.task_done', TEAM_ALL, { excludeActor: true }),
    ]
    for (const one of lines) expect(desk([flow('a', [one])]).moves.refusal(from('a'), 'kim')).toBeNull()
    // Nobody causes an event of an Add-on, so nobody is passed over.
    expect(desk([flow('a', [line('one', DRAFT, TEAM_ALL, { excludeActor: true })])]).moves.refusal(from('a'), 'kim')).not.toBeNull()
  })

  it('is free where the server withholds the group\'s delivery from the member', () => {
    const { moves } = desk([
      flow('shared', [line('one', DRAFT, TEAM_ALL)]), flow('operator', ONE, { operatorAuthority: true }),
    ], { owners: { kim: 'you' } })
    expect(moves.refusal(from('operator'), 'kim')).toBeNull()
    expect(moves.refusal(from('operator'), 'min')).not.toBeNull()
  })

  it('is refused for one event where the Keeper gets every event of its sender', () => {
    const { moves } = desk([flow('every', [line('one', `${DESK}.out.all`, inbox('park'))]), flow('a', ONE)])
    expect(moves.refusal(from('a'), 'park')).not.toBeNull()
    expect(moves.refusal(from('a'), 'kim')).toBeNull()
  })

  it('does not stop a line of the group from being moved to one of its members', async () => {
    const { moves, lines, settled } = desk([flow('a', [line('one', DRAFT, TEAM_ALL)])])
    const end = { kind: 'end', flow: 'a', end: 'group:team' } as const
    expect(moves.refusal(from('a'), 'kim')).not.toBeNull()
    expect(moves.refusal({ ...end, end: 'keeper:kim' }, 'kim')).not.toBeNull()
    expect(moves.refusal(end, 'kim')).toBeNull()
    moves.move(end.flow, end.end, 'kim')
    await settled()
    expect(lines('a')).toEqual([['one', DRAFT, inbox('kim'), 'NOW']])
  })
})
