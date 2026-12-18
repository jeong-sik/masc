import { describe, expect, it } from 'vitest'
import { inJack, moduleAddrKey, outJack, parseModuleAddr } from './patchbay-address'
import {
  buildFlowSummaryChips,
  cableDelivery,
  canConnectJacks,
  carriesGuest,
  createEmptyPatch,
  parseInJack,
  parseOutJack,
  patchRequiresOperatorAuthority,
  portLabelOn,
  shortJackLabel,
  type PatchbayCable,
} from './patchbay-model'
import { traceCablePulse } from './patchbay-signal-flow'

// The jacks of the guide's guest patch: a Keeper's guest message runs a walk, and the walk's answer goes back
// to the guest.
const walk = moduleAddrKey({ kind: 'walk', id: 'imp-guest' })
const keeper = moduleAddrKey({ kind: 'keeper', name: 'imp' })
const guestMessage = outJack(keeper, 'guest_message')
const guestReply = inJack(keeper, 'guest_reply')
const run = inJack(walk, 'run')
const answered = outJack(walk, 'answered')

function cable(id: string, fromJack: string, toJack: string): PatchbayCable {
  return { id, fromJack, toJack, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, lastSubjectKey: null, lastFiredAt: null }
}

describe('a walk address', () => {
  it('is read and written back as the server writes it', () => {
    expect(parseModuleAddr('walk:imp-guest')).toEqual({ kind: 'walk', id: 'imp-guest' })
    expect(walk).toBe('walk:imp-guest')
  })

  it('is refused when its id is not a slug', () => {
    expect(parseModuleAddr('walk:Imp Guest')).toBeNull()
    expect(parseModuleAddr('walk:')).toBeNull()
  })
})

describe('walk and guest jacks', () => {
  it('reads the three ways a walk ends and the one port that runs it', () => {
    expect(parseOutJack(answered)?.port).toEqual({ kind: 'walk_answered' })
    expect(parseOutJack(outJack(walk, 'blocked'))?.port).toEqual({ kind: 'walk_blocked' })
    expect(parseOutJack(outJack(walk, 'failed'))?.port).toEqual({ kind: 'walk_failed' })
    expect(parseInJack(run)?.port).toEqual({ kind: 'walk_run' })
  })

  it('reads no other port on a walk', () => {
    expect(parseOutJack(outJack(walk, 'all'))).toBeNull()
    expect(parseOutJack(outJack(walk, 'turn_closed'))).toBeNull()
    expect(parseInJack(inJack(walk, 'inbox'))).toBeNull()
    expect(parseInJack(inJack(walk, 'guest_reply'))).toBeNull()
  })

  it('reads the guest ports on a Keeper and on no other module', () => {
    expect(parseOutJack(guestMessage)?.port).toEqual({ kind: 'guest_message' })
    expect(parseInJack(guestReply)?.port).toEqual({ kind: 'guest_reply' })
    expect(parseOutJack(outJack('group:builders', 'guest_message'))).toBeNull()
    expect(parseInJack(inJack('group:builders', 'guest_reply'))).toBeNull()
    expect(parseInJack(inJack(keeper, 'run'))).toBeNull()
  })

  it('names them in words', () => {
    expect(shortJackLabel(guestMessage)).toBe('imp · 손님 메시지')
    expect(shortJackLabel(run)).toBe('imp-guest · 실행')
    expect(shortJackLabel(answered)).toBe('imp-guest · 답함')
    expect(shortJackLabel(outJack(walk, 'blocked'))).toBe('imp-guest · 검토에서 막힘')
    expect(shortJackLabel(guestReply)).toBe('imp · 손님에게 답장')
  })

  // `blocked` is also a goal's phase, and an Add-on names its outputs itself: neither is a reviewer's refusal.
  it('reads a walk\'s port names as a walk\'s on a walk only', () => {
    expect(portLabelOn('walk', 'blocked')).toBe('검토에서 막힘')
    expect(portLabelOn('goal', 'blocked')).toBe('blocked')
    expect(portLabelOn('addon', 'answered')).toBe('answered')
    const chips = buildFlowSummaryChips([cable('c-1', outJack('goal:g-1', 'blocked'), inJack(keeper, 'inbox'))], [], [])
    expect(chips.map((chip) => chip.from)).toEqual(['목표 g-1 blocked'])
  })

  it('carries no wake timing: a walk and a guest reply are not a Keeper turn', () => {
    expect(cableDelivery({ toJack: run })).toEqual({ kind: 'port', label: '실행' })
    expect(cableDelivery({ toJack: guestReply })).toEqual({ kind: 'port', label: '손님에게 답장' })
  })
})

describe('buildFlowSummaryChips', () => {
  it('says a walk\'s answer goes to the Keeper\'s guest, not to the Keeper', () => {
    const chips = buildFlowSummaryChips([cable('c-1', guestMessage, run), cable('c-2', answered, guestReply)], [], [])
    expect(chips.map((chip) => chip.label)).toEqual(['imp 손님 메시지 → imp-guest', 'imp-guest 답함 → imp 손님에게 답장'])
  })
})

describe('canConnectJacks with a walk', () => {
  it('takes the two cables of a guest patch', () => {
    expect(canConnectJacks(guestMessage, run)).toEqual({ ok: true })
    expect(canConnectJacks(answered, guestReply)).toEqual({ ok: true })
  })

  it('runs a walk on an event that points at a record, and on no event that points at none', () => {
    expect(canConnectJacks(outJack('domain:tasks', 'task_done'), run)).toEqual({ ok: true })
    expect(canConnectJacks(answered, inJack('walk:second', 'run'))).toEqual({ ok: true })
    // A block or a failure stored no answer, and a group falling idle names no record.
    for (const from of [outJack(walk, 'blocked'), outJack(walk, 'failed'), outJack('group:builders', 'all_idle')]) {
      expect(canConnectJacks(from, inJack('walk:second', 'run'))).toEqual({ ok: false, reason: 'incompatible_payload_ref' })
    }
  })

  it('needs operator authority to run a walk or to answer a guest', () => {
    expect(canConnectJacks(guestMessage, run, [], [], { isAdmin: false }))
      .toEqual({ ok: false, reason: 'operator_authority_required' })
    expect(canConnectJacks(answered, guestReply, [], [], { isAdmin: false }))
      .toEqual({ ok: false, reason: 'operator_authority_required' })
    // A walk's answer into a Keeper's inbox is an ordinary wake.
    expect(canConnectJacks(answered, inJack(keeper, 'inbox'), [], [], { isAdmin: false })).toEqual({ ok: true })
  })

  it('refuses a cable that would run a walk on its own answer', () => {
    expect(canConnectJacks(answered, run)).toEqual({ ok: false, reason: 'turnless_addon_cycle' })
    const first = cable('c-1', answered, inJack('walk:second', 'run'))
    expect(canConnectJacks(outJack('walk:second', 'answered'), run, [], [first]))
      .toEqual({ ok: false, reason: 'turnless_addon_cycle' })
  })

  // A walk belongs to the patch that declares it: another patch's walk of the same name is another walk.
  it('closes no cycle through a walk of the same name in another patch', () => {
    const peer = { ...createEmptyPatch('peer'), enabled: true, cables: [cable('p-1', answered, inJack('walk:second', 'run'))] }
    expect(canConnectJacks(outJack('walk:second', 'answered'), run, [], [], { peerEnabledPatches: [peer] })).toEqual({ ok: true })
  })
})

describe('patchRequiresOperatorAuthority', () => {
  it('is true of a patch that declares a walk, and of one whose cable runs a walk or answers a guest', () => {
    const plain = { operatorAuthority: false, cables: [cable('c-1', answered, inJack(keeper, 'inbox'))] }
    expect(patchRequiresOperatorAuthority(plain)).toBe(false)
    const declared = { id: 'imp-guest', keeper: 'imp', tools: [], memory: 'none', review: null, instructions: '' }
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [], walks: [declared] })).toBe(true)
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [cable('c-1', guestMessage, run)] })).toBe(true)
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [cable('c-1', answered, guestReply)] })).toBe(true)
  })
})

describe('a guest cable', () => {
  it('is one that carries a guest\'s message or the answer to it', () => {
    expect(carriesGuest(cable('c-1', guestMessage, run))).toBe(true)
    expect(carriesGuest(cable('c-2', answered, guestReply))).toBe(true)
    expect(carriesGuest(cable('c-3', answered, inJack(keeper, 'inbox')))).toBe(false)
  })

  // The answer opens no turn of the Keeper: a preview that went on from it would show the answer bringing a new
  // guest message.
  it('ends the pass preview at the answer to the guest', () => {
    const cables = [
      cable('guest-in', guestMessage, run),
      cable('guest-out', answered, guestReply),
      cable('after-turn', outJack(keeper, 'turn_closed'), inJack('keeper:b-1', 'inbox')),
    ]
    expect(traceCablePulse('guest-out', cables, []).hops.map((hop) => hop.cableId)).toEqual(['guest-out'])
    expect(traceCablePulse('guest-in', cables, []).hops.map((hop) => hop.cableId)).toEqual(['guest-in', 'guest-out'])
  })
})
