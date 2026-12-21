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
  renderPatchToml,
  shortJackLabel,
  type PatchbayCable,
} from './patchbay-model'
import { traceCablePulse } from './patchbay-signal-flow'

// A Keeper's guest path: the guest's message opens the Keeper's guest turn, and the turn's answer goes back to
// the guest. A walk runs on a Task the Keeper made.
const walk = moduleAddrKey({ kind: 'walk', id: 'imp-guest' })
const keeper = moduleAddrKey({ kind: 'keeper', name: 'imp' })
const guestMessage = outJack(keeper, 'guest_message')
const guestTurn = inJack(keeper, 'guest_turn')
const guestAnswer = outJack(keeper, 'guest_answer')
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
    expect(parseInJack(guestTurn)?.port).toEqual({ kind: 'guest_turn' })
    expect(parseOutJack(guestAnswer)?.port).toEqual({ kind: 'guest_answer' })
    expect(parseInJack(guestReply)?.port).toEqual({ kind: 'guest_reply' })
    for (const port of ['guest_message', 'guest_answer']) {
      expect(parseOutJack(outJack('group:builders', port))).toBeNull()
      expect(parseOutJack(outJack(walk, port))).toBeNull()
    }
    expect(parseInJack(inJack('group:builders', 'guest_turn'))).toBeNull()
    expect(parseInJack(inJack('group:builders', 'guest_reply'))).toBeNull()
    expect(parseInJack(inJack(walk, 'guest_turn'))).toBeNull()
    expect(parseInJack(inJack(keeper, 'run'))).toBeNull()
  })

  it('names them in words', () => {
    expect(shortJackLabel(guestMessage)).toBe('imp · 손님 메시지')
    expect(shortJackLabel(guestTurn)).toBe('imp · 손님 턴')
    expect(shortJackLabel(guestAnswer)).toBe('imp · 손님 답')
    expect(shortJackLabel(guestReply)).toBe('imp · 손님에게 답장')
    expect(shortJackLabel(run)).toBe('imp-guest · 실행')
    expect(shortJackLabel(answered)).toBe('imp-guest · 답함')
    expect(shortJackLabel(outJack(walk, 'blocked'))).toBe('imp-guest · 검토에서 막힘')
  })

  // `blocked` is also a goal's phase, and an Add-on names its outputs itself: neither is a reviewer's refusal.
  it('reads a walk\'s port names as a walk\'s on a walk only', () => {
    expect(portLabelOn('walk', 'blocked')).toBe('검토에서 막힘')
    expect(portLabelOn('goal', 'blocked')).toBe('blocked')
    expect(portLabelOn('addon', 'answered')).toBe('answered')
    const chips = buildFlowSummaryChips([cable('c-1', outJack('goal:g-1', 'blocked'), inJack(keeper, 'inbox'))], [], [])
    expect(chips.map((chip) => chip.from)).toEqual(['목표 g-1 blocked'])
  })

  // The host takes a guest's message to the guest turn and the answer to the guest: no inbox wake to time.
  it('carries no wake timing: a walk and the guest path do not go through the inbox', () => {
    expect(cableDelivery({ toJack: run })).toEqual({ kind: 'port', label: '실행' })
    expect(cableDelivery({ toJack: guestTurn })).toEqual({ kind: 'port', label: '손님 턴' })
    expect(cableDelivery({ toJack: guestReply })).toEqual({ kind: 'port', label: '손님에게 답장' })
  })
})

describe('buildFlowSummaryChips', () => {
  it('names the guest path\'s ends, not the Keeper alone', () => {
    const chips = buildFlowSummaryChips([cable('c-1', guestMessage, guestTurn), cable('c-2', guestAnswer, guestReply)], [], [])
    expect(chips.map((chip) => chip.label)).toEqual(['imp 손님 메시지 → imp 손님 턴', 'imp 손님 답 → imp 손님에게 답장'])
  })
})

describe('canConnectJacks with a guest path', () => {
  it('takes the two cables of a guest path', () => {
    expect(canConnectJacks(guestMessage, guestTurn)).toEqual({ ok: true })
    expect(canConnectJacks(guestAnswer, guestReply)).toEqual({ ok: true })
  })

  it('needs operator authority for either end of it', () => {
    expect(canConnectJacks(guestMessage, guestTurn, [], [], { isAdmin: false }))
      .toEqual({ ok: false, reason: 'operator_authority_required' })
    expect(canConnectJacks(guestAnswer, guestReply, [], [], { isAdmin: false }))
      .toEqual({ ok: false, reason: 'operator_authority_required' })
  })
})

describe('canConnectJacks with a walk', () => {
  it('runs a walk on a Task the Keeper made and takes its answer to the inbox', () => {
    expect(canConnectJacks(outJack(keeper, 'task_created'), run)).toEqual({ ok: true })
    expect(canConnectJacks(answered, inJack(keeper, 'inbox'))).toEqual({ ok: true })
  })

  it('runs a walk on an event that points at a record, and on no event that points at none', () => {
    expect(canConnectJacks(outJack('domain:tasks', 'task_done'), run)).toEqual({ ok: true })
    expect(canConnectJacks(answered, inJack('walk:second', 'run'))).toEqual({ ok: true })
    // A block or a failure stored no answer, and a group falling idle names no record.
    for (const from of [outJack(walk, 'blocked'), outJack(walk, 'failed'), outJack('group:builders', 'all_idle')]) {
      expect(canConnectJacks(from, inJack('walk:second', 'run'))).toEqual({ ok: false, reason: 'incompatible_payload_ref' })
    }
  })

  it('needs operator authority to run a walk', () => {
    expect(canConnectJacks(outJack(keeper, 'task_created'), run, [], [], { isAdmin: false }))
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
  it('is true of a patch that declares a walk, and of one whose cable runs a walk or ends on the guest path', () => {
    const plain = { operatorAuthority: false, cables: [cable('c-1', answered, inJack(keeper, 'inbox'))] }
    expect(patchRequiresOperatorAuthority(plain)).toBe(false)
    const declared = { id: 'imp-guest', keeper: 'imp', tools: [], memory: 'none', review: null, instructions: '' }
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [], walks: [declared] })).toBe(true)
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [cable('c-1', outJack(keeper, 'task_created'), run)] })).toBe(true)
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [cable('c-1', guestMessage, guestTurn)] })).toBe(true)
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [cable('c-1', guestAnswer, guestReply)] })).toBe(true)
  })

  // A person who turns their own guest path off saves the patch: written as an operator's, the server refuses it.
  it('leaves a guest path in a person\'s own patch theirs, and a walk an operator\'s', () => {
    const path = [cable('c-1', guestMessage, guestTurn), cable('c-2', guestAnswer, guestReply)]
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, owned: true, cables: path })).toBe(false)
    expect(renderPatchToml({ ...createEmptyPatch('guests'), owned: true, cables: path })).toContain('operator_authority = false')
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, owned: true, cables: [cable('c-1', guestMessage, run)] })).toBe(true)
  })
})

describe('a guest cable', () => {
  it('is one that starts or ends on the guest path', () => {
    expect(carriesGuest(cable('c-1', guestMessage, guestTurn))).toBe(true)
    expect(carriesGuest(cable('c-2', guestAnswer, guestReply))).toBe(true)
    expect(carriesGuest(cable('c-3', guestMessage, run))).toBe(true)
    expect(carriesGuest(cable('c-4', answered, guestReply))).toBe(true)
    expect(carriesGuest(cable('c-5', answered, inJack(keeper, 'inbox')))).toBe(false)
  })

  // A guest turn is a turn of the Keeper, so the Keeper's other jacks ring after it. A turn rings no guest message,
  // and only a guest turn answers a guest; the answer opens no turn.
  it('follows the guest path in the pass preview as the host does', () => {
    const cables = [
      cable('guest-in', guestMessage, guestTurn),
      cable('guest-out', guestAnswer, guestReply),
      cable('after-turn', outJack(keeper, 'turn_closed'), inJack('keeper:b-1', 'inbox')),
      cable('woken', outJack('keeper:b-1', 'turn_closed'), inJack(keeper, 'inbox')),
    ]
    const hops = (id: string) => traceCablePulse(id, cables, []).hops.map((hop) => hop.cableId)
    expect(hops('guest-out')).toEqual(['guest-out'])
    expect(hops('guest-in')).toEqual(['guest-in', 'guest-out', 'after-turn', 'woken'])
    expect(hops('woken')).toEqual(['woken', 'after-turn'])
  })
})
