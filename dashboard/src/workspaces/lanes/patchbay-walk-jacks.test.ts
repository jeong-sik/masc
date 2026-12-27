import { describe, expect, it } from 'vitest'
import { inJack, moduleAddrKey, outJack, parseModuleAddr } from '../../lib/patchbay-address'
import {
  buildFlowSummaryChips,
  bringsOwnerMentions,
  cableDelivery,
  canConnectJacks,
  carriesConnector,
  createEmptyPatch,
  humanFilterLabel,
  newCable,
  parseInJack,
  parseOutJack,
  patchRequiresOperatorAuthority,
  portLabelOn,
  renderPatchToml,
  shortJackLabel,
  wakeOptionsFor,
  type PatchbayCable,
} from '../../patchbay/patchbay-model'
import { traceCablePulse } from './patchbay-signal-flow'

// A channel message opens the Keeper's turn, whose answer returns to that conversation.
const access = { editable: true, deletable: true, owner: { id: 'user-1', mine: true } }
const walk = moduleAddrKey({ kind: 'walk', id: 'imp-guest' })
const keeper = moduleAddrKey({ kind: 'keeper', name: 'imp' })
const connectorMessage = outJack(keeper, 'connector_message')
const connectorTurn = inJack(keeper, 'connector_turn')
const connectorAnswer = outJack(keeper, 'connector_answer')
const connectorReply = inJack(keeper, 'connector_reply')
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

describe('walk and connector jacks', () => {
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
    expect(parseInJack(inJack(walk, 'connector_reply'))).toBeNull()
  })

  it('reads the connector ports on a Keeper and on no other module', () => {
    expect(parseOutJack(connectorMessage)?.port).toEqual({ kind: 'connector_message' })
    expect(parseInJack(connectorTurn)?.port).toEqual({ kind: 'connector_turn' })
    expect(parseOutJack(connectorAnswer)?.port).toEqual({ kind: 'connector_answer' })
    expect(parseInJack(connectorReply)?.port).toEqual({ kind: 'connector_reply' })
    for (const port of ['connector_message', 'connector_answer']) {
      expect(parseOutJack(outJack('group:builders', port))).toBeNull()
      expect(parseOutJack(outJack(walk, port))).toBeNull()
    }
    expect(parseInJack(inJack('group:builders', 'connector_turn'))).toBeNull()
    expect(parseInJack(inJack('group:builders', 'connector_reply'))).toBeNull()
    expect(parseInJack(inJack(walk, 'connector_turn'))).toBeNull()
    expect(parseInJack(inJack(keeper, 'run'))).toBeNull()
  })

  it('names them in words', () => {
    expect(shortJackLabel(connectorMessage)).toBe('imp · 채널 메시지')
    expect(shortJackLabel(connectorTurn)).toBe('imp · 채널 턴')
    expect(shortJackLabel(connectorAnswer)).toBe('imp · 채널 답변')
    expect(shortJackLabel(connectorReply)).toBe('imp · 채널로 답장')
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

  it('carries no wake timing: a walk and the connector path do not go through the inbox', () => {
    expect(cableDelivery({ toJack: run })).toEqual({ kind: 'port', label: '실행' })
    expect(cableDelivery({ toJack: connectorTurn })).toEqual({ kind: 'port', label: '채널 턴' })
    expect(cableDelivery({ toJack: connectorReply })).toEqual({ kind: 'port', label: '채널로 답장' })
  })
})

describe('buildFlowSummaryChips', () => {
  it('names the connector path\'s ends, not the Keeper alone', () => {
    const chips = buildFlowSummaryChips([cable('c-1', connectorMessage, connectorTurn), cable('c-2', connectorAnswer, connectorReply)], [], [])
    expect(chips.map((chip) => chip.label)).toEqual(['imp 채널 메시지 → imp 채널 턴', 'imp 채널 답변 → imp 채널로 답장'])
  })
})

describe('canConnectJacks with a connector path', () => {
  it('takes the two cables of a connector path', () => {
    expect(canConnectJacks(connectorMessage, connectorTurn)).toEqual({ ok: true })
    expect(canConnectJacks(connectorAnswer, connectorReply)).toEqual({ ok: true })
  })

  it('refuses mismatched ports, other Keepers and ordinary cables into a channel', () => {
    for (const [from, to] of [
      [connectorMessage, connectorReply],
      [connectorAnswer, connectorTurn],
      [connectorMessage, inJack('keeper:other', 'connector_turn')],
      [connectorAnswer, inJack('keeper:other', 'connector_reply')],
      [connectorMessage, inJack(keeper, 'inbox')],
      [connectorAnswer, run],
      [answered, connectorReply],
      [outJack(keeper, 'turn_closed'), connectorTurn],
    ] as const) {
      expect(canConnectJacks(from, to), `${from} → ${to}`).toEqual({ ok: false, reason: 'incompatible_module_port' })
    }
  })

  it('permits a connector on an owned patch without granting walk authority', () => {
    const own = { isAdmin: false, owned: true }
    expect(canConnectJacks(connectorMessage, connectorTurn, [], [], own)).toEqual({ ok: true })
    expect(canConnectJacks(connectorAnswer, connectorReply, [], [], own)).toEqual({ ok: true })
    expect(canConnectJacks(outJack(keeper, 'task_created'), run, [], [], own))
      .toEqual({ ok: false, reason: 'operator_authority_required' })
  })

  it('needs operator authority for either end of it', () => {
    expect(canConnectJacks(connectorMessage, connectorTurn, [], [], { isAdmin: false }))
      .toEqual({ ok: false, reason: 'operator_authority_required' })
    expect(canConnectJacks(connectorAnswer, connectorReply, [], [], { isAdmin: false }))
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
  it('is true of a patch that declares a walk, and of one whose cable runs a walk or ends on the connector path', () => {
    const plain = { operatorAuthority: false, cables: [cable('c-1', answered, inJack(keeper, 'inbox'))] }
    expect(patchRequiresOperatorAuthority(plain)).toBe(false)
    const declared = { id: 'imp-guest', keeper: 'imp', tools: [], memory: 'none', review: null, instructions: '' }
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [], walks: [declared] })).toBe(true)
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [cable('c-1', outJack(keeper, 'task_created'), run)] })).toBe(true)
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [cable('c-1', connectorMessage, connectorTurn)] })).toBe(true)
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, cables: [cable('c-1', connectorAnswer, connectorReply)] })).toBe(true)
  })

  // A person who turns their own connector path off saves the patch: written as an operator's, the server refuses it.
  it('leaves a connector path in a person\'s own patch theirs, and a walk an operator\'s', () => {
    const path = [cable('c-1', connectorMessage, connectorTurn), cable('c-2', connectorAnswer, connectorReply)]
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, access, cables: path })).toBe(false)
    expect(renderPatchToml({ ...createEmptyPatch('guests'), access, cables: path })).toContain('operator_authority = false')
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, access, cables: [cable('c-1', connectorMessage, run)] })).toBe(true)
  })
})

describe('a connector cable', () => {
  it('names alternative writers and keeps unrecognized values intact', () => {
    expect(humanFilterLabel('writer:guest,linked_person')).toBe('초대받은 손님 또는 연결된 사람')
    for (const raw of ['writer:', 'writer:guest,', 'writer:guest,guest', 'writer:web', 'writer:guest,file', 'writer:toString']) {
      expect(humanFilterLabel(raw)).toBe(raw)
    }
    const c = { ...cable('c-1', connectorMessage, connectorTurn), whenFilter: '' }
    expect(renderPatchToml({ ...createEmptyPatch('connector'), cables: [c] })).toContain('when = ""')
  })


  it('is one that starts or ends on the connector path', () => {
    expect(carriesConnector(cable('c-1', connectorMessage, connectorTurn))).toBe(true)
    expect(carriesConnector(cable('c-2', connectorAnswer, connectorReply))).toBe(true)
    expect(carriesConnector(cable('c-3', connectorMessage, run))).toBe(true)
    expect(carriesConnector(cable('c-4', answered, connectorReply))).toBe(true)
    expect(carriesConnector(cable('c-5', answered, inJack(keeper, 'inbox')))).toBe(false)
  })

  // Only the channel starts this path. Its turn emits ordinary events and one answer, which starts no turn.
  it('follows the connector path in the pass preview as the host does', () => {
    const cables = [
      cable('guest-in', connectorMessage, connectorTurn),
      cable('guest-out', connectorAnswer, connectorReply),
      cable('after-turn', outJack(keeper, 'turn_closed'), inJack('keeper:b-1', 'inbox')),
      cable('woken', outJack('keeper:b-1', 'turn_closed'), inJack(keeper, 'inbox')),
    ]
    const hops = (id: string) => traceCablePulse(id, cables, []).hops.map((hop) => hop.cableId)
    expect(hops('guest-out')).toEqual(['guest-out'])
    expect(hops('guest-in')).toEqual(['guest-in', 'guest-out', 'after-turn', 'woken'])
    expect(hops('woken')).toEqual(['woken', 'after-turn'])
  })
})

// Someone else's channel post that calls the owner of the Keeper's app. It wakes the Keeper through its inbox.
describe('an owner-mention cable', () => {
  const ownerMention = outJack(keeper, 'owner_mention')
  const inbox = inJack(keeper, 'inbox')

  it('leaves a Keeper only, and enters the same Keeper\'s inbox', () => {
    expect(parseOutJack(ownerMention)?.port).toEqual({ kind: 'owner_mention' })
    expect(parseOutJack(outJack('group:builders', 'owner_mention'))).toBeNull()
    expect(canConnectJacks(ownerMention, inbox)).toEqual({ ok: true })
    for (const to of [inJack('keeper:other', 'inbox'), connectorTurn, run, inJack('group:builders', 'broadcast')]) {
      expect(canConnectJacks(ownerMention, to).ok, to).toBe(false)
    }
  })

  it('takes an operator\'s patch, a person\'s own Keeper or not', () => {
    expect(canConnectJacks(ownerMention, inbox, [], [], { isAdmin: false, owned: true }))
      .toEqual({ ok: false, reason: 'operator_authority_required' })
    expect(patchRequiresOperatorAuthority({ operatorAuthority: false, access, cables: [cable('c-1', ownerMention, inbox)] }))
      .toBe(true)
  })

  it('starts with no channel chosen, wakes at once and writes its channels down', () => {
    const plugged = newCable([], ownerMention, inbox)
    expect(humanFilterLabel(plugged.whenFilter)).toBe('채널을 고르지 않음')
    // The server refuses this line. An "any" here would be every signal, and "channel:any" every channel.
    expect(renderPatchToml({ ...createEmptyPatch('calls'), cables: [plugged] })).toContain('when = "channel:"')
    expect(bringsOwnerMentions(plugged)).toBe(true)
    expect(carriesConnector(plugged)).toBe(false)
    expect(wakeOptionsFor(plugged).map((option) => option.mode)).toEqual(['NOW'])
    const chosen = { ...plugged, whenFilter: 'channel:C0123456789,G0987' }
    expect(renderPatchToml({ ...createEmptyPatch('calls'), cables: [chosen] })).toContain('when = "channel:C0123456789,G0987"')
    expect(newCable([], outJack(keeper, 'turn_closed'), inbox).whenFilter).toBe('any')
  })

  it('names the channels and leaves what it cannot read as written', () => {
    expect(humanFilterLabel('channel:any')).toBe('모든 채널')
    expect(humanFilterLabel('channel:C0123456789,G0987')).toBe('채널 C0123456789, G0987')
    for (const raw of ['channel:C1,', 'channel:C1,C1', 'channel:D0123', 'channel:general']) {
      expect(humanFilterLabel(raw)).toBe(raw)
    }
  })

  it('is not lit by a turn of its Keeper: only a channel post calls the owner', () => {
    const cables = [cable('call', ownerMention, inbox), cable('woken', outJack('keeper:b-1', 'turn_closed'), inbox)]
    expect(traceCablePulse('woken', cables, []).hops.map((hop) => hop.cableId)).toEqual(['woken'])
  })
})
