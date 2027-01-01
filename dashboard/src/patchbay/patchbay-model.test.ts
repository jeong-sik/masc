import { readFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { describe, expect, it } from 'vitest'
import { validatePatchSlug } from '../lib/patchbay-slug'
import { moduleAddrKey, parseModuleAddr } from '../lib/patchbay-address'
import { filterPatchByGoal } from './patchbay-goal-links'
import {
  buildFlowSummaryChips,
  canConnectJacks,
  classifyCableSignal,
  classifyCableTemporalState,
  encodeFilterExpr,
  encodeGateExpr,
  evaluateGateState,
  formatLastActivityKo,
  formatRelativeTimeKo,
  GOAL_PHASE_OPTIONS,
  humanGateLabel,
  LIVE_SIGNAL_WINDOW_SEC,
  newCable,
  parseFilterExpr,
  parseGateExpr,
  parseInJack,
  parseOutJack,
  patchRequiresOperatorAuthority,
  removeUtilityFromPatch,
  renderPatchToml,
  wakeOptionsFor,
  type PatchbayCable,
  type PatchbayPatch,
  type PatchbayUtility,
} from './patchbay-model'
import { makePatchFixture, makeUtilities } from './patchbay-model.test-fixture'

describe('server jack grammar in the rack', () => {
  it('accepts each Goal phase on the Goal and workspace stream and refuses other facts and inputs', () => {
    for (const owner of ['goal:release', 'goal:release.out.1 beta', 'domain:goals']) {
      for (const port of ['phase_changed', 'criterion_reviewed', 'measured', ...GOAL_PHASE_OPTIONS.map((phase) => phase.value)]) {
        const output = `${owner}.out.${port}`
        expect(canConnectJacks(output, 'keeper:reader.in.inbox')).toEqual({ ok: true })
      }
      expect(canConnectJacks(`${owner}.out.task_done`, 'keeper:reader.in.inbox').ok).toBe(false)
      expect(canConnectJacks('domain:tasks.out.task_done', `${owner}.in.inbox`).ok).toBe(false)
    }
  })

  it('connects dotted Keeper IDs and refuses padded Goal IDs', () => {
    expect(canConnectJacks('keeper:dev.out.one.out.turn_closed', 'keeper:ops.in.one.in.inbox')).toEqual({ ok: true })
    expect(canConnectJacks('goal: draft.out.completed', 'keeper:ops.in.inbox').ok).toBe(false)
  })

  // The server ends a jack's marker at the last dot, so a name can hold one and a port cannot.
  it('refuses a port that holds a dot', () => {
    expect(parseOutJack('addon:run1/wkbl.out.summary')?.portName).toBe('summary')
    expect(parseOutJack('addon:run1/wkbl.out.summary.daily')).toBeNull()
    expect(parseInJack('addon:run1/wkbl.in.act:send.now')).toBeNull()
  })

  it('accepts Task transition ports on their domain and refuses removed sources', () => {
    for (const port of ['task_claimed', 'task_started', 'task_done', 'task_cancelled']) {
      expect(canConnectJacks(`domain:tasks.out.${port}`, 'keeper:reader.in.inbox', [], [])).toEqual({ ok: true })
      expect(canConnectJacks(`keeper:writer.out.${port}`, 'keeper:reader.in.inbox', [], []).ok).toBe(false)
    }
    for (const source of ['schedule:hourly.out.completed', 'schedule:hourly.out.failed', 'connector:slack.out.message_received',
      'domain:artifacts.out.all', 'domain:candle.out.payout_recorded', 'group:desk.out.artifact_published']) {
      expect(canConnectJacks(source, 'keeper:reader.in.inbox', [], []).ok).toBe(false)
    }
  })
})

describe('patchbay-model', () => {
  const utils = makeUtilities()

  it('offers an active-turn cue only on individual add-on outputs to a Keeper inbox', () => {
    const signals = (fromJack: string, toJack = 'keeper:dj.in.inbox') =>
      wakeOptionsFor({ fromJack, toJack }).map(option => option.mode)
    const source = 'addon:show/live.out.return'
    expect(signals(source)).toContain('STEER')
    for (const other of ['addon:show/live.out.all', 'addon:show/live.out.action_completed:send',
      'addon:show/live.out.exact:return',
      'schedule:alarm.out.tick', 'keeper:producer.out.all']) {
      expect(signals(other)).not.toContain('STEER')
    }
    expect(signals(source, 'group:hosts.in.dispatch_one')).not.toContain('STEER')
  })

  it('reads an exact request apart from an announced output of the same name', () => {
    const portOf = (jack: string) => parseOutJack(jack)?.port
    expect(portOf('addon:show/quiz.out.exact:grade')).toEqual({ kind: 'addon_exact', outputId: 'grade' })
    expect(portOf('addon:show/quiz.out.grade')).toEqual({ kind: 'addon_output', outputId: 'grade' })
    expect(parseOutJack('addon:show/quiz.out.exact:')).toBeNull()
  })

  it('keeps literal IDs distinct from escaped schedule components in cable endpoints', () => {
    for (const [id, address] of [
      ['radio.am', 'schedule:.radio%2Eam'],
      ['radio%2Eam', 'schedule:radio%2Eam'],
      ['.radio%2Eam', 'schedule:.%2Eradio%252Eam'],
      [' DJ.out.밤\n', 'schedule:.%20DJ%2Eout%2E%EB%B0%A4%0A'],
    ] as const) {
      const owner = { kind: 'schedule', id } as const
      expect(moduleAddrKey(owner)).toBe(address)
      expect(parseOutJack(`${address}.out.tick`)?.owner).toEqual(owner)
      expect(canConnectJacks(`${address}.out.tick`, 'keeper:radio-dj.in.inbox')).toEqual({ ok: true })
    }
    for (const invalid of ['schedule:.radio', 'schedule:.radio%2eam', 'schedule:.%20', 'schedule:.%FF%20']) {
      expect(parseModuleAddr(invalid)).toBeNull()
    }
  })

  it('writes every Add-on id into an address and reads the same id back', () => {
    for (const [runId, installationId, address] of [
      ['home', 'kitchen:radio', 'addon:home/kitchen:radio'],
      ['home', '라디오', 'addon:home/라디오'],
      ['home', 'radio.main', 'addon:home/.radio%2Emain'],
      ['home', 'my radio', 'addon:home/.my%20radio'],
      ['a', 'b/c', 'addon:a/.b%2Fc'],
      ['a/b', 'c', 'addon:.a%2Fb/c'],
    ] as const) {
      const owner = { kind: 'addon', runId, installationId } as const
      expect(moduleAddrKey(owner)).toBe(address)
      expect(parseOutJack(`${address}.out.rows`)?.owner).toEqual(owner)
      expect(canConnectJacks(`${address}.out.rows`, 'keeper:dj.in.inbox')).toEqual({ ok: true })
    }
    for (const invalid of ['addon:home/radio.main', 'addon:home/.radio', 'addon:a/b/c', 'addon:/c', 'addon:a/']) {
      expect(parseModuleAddr(invalid)).toBeNull()
    }
  })

  it('connects schedule outputs only to direct Keeper inboxes', () => {
    const otherInputs = [
      'group:crew.in.broadcast', 'group:crew.in.dispatch_one', 'group:crew.in.route_owner', 'group:crew.in.quorum:2',
      'addon:run1/player.in.refresh', 'addon:run1/player.in.act:play', 'panel:show.in.deliberate',
      'utility:review-gate.in.trigger',
    ]
    for (const port of ['tick', 'all']) {
      const source = `schedule:radio-clock.out.${port}`
      for (const inbox of ['keeper:radio-dj.in.inbox', 'keeper:producer.in.inbox']) {
        expect(canConnectJacks(source, inbox)).toEqual({ ok: true })
      }
      for (const target of otherInputs) {
        expect(canConnectJacks(source, target, utils)).toEqual({ ok: false, reason: 'incompatible_module_port' })
      }
    }
    const panel: PatchbayUtility = { id: 'show-input', kind: 'PANEL_INPUT', panelPreset: 'show', branches: [], gate: null }
    for (const target of otherInputs) {
      expect(canConnectJacks('domain:tasks.out.all', target, [...utils, panel])).toEqual({ ok: true })
    }
    expect(canConnectJacks('schedule:radio-clock.out.tick', 'schedule:another-clock.in.inbox'))
      .toEqual({ ok: false, reason: 'output_only_target' })
  })

  it('lets a cable start at each ending of a check, from a group or a Keeper', () => {
    for (const port of ['check_passed', 'check_failed', 'check_stopped', 'check_invalid']) {
      for (const from of ['group:web-desk', 'keeper:page-maker']) {
        expect(canConnectJacks(`${from}.out.${port}`, 'keeper:lead.in.inbox', utils), `${from} ${port}`).toEqual({ ok: true })
      }
      expect(canConnectJacks(`domain:tasks.out.${port}`, 'keeper:lead.in.inbox', utils))
        .toEqual({ ok: false, reason: 'invalid_from_jack' })
    }
  })

  it('lets a cable start at a rejection whose flaws did not shrink, where a verdict starts', () => {
    for (const from of ['domain:verifier', 'group:web-desk', 'keeper:page-maker']) {
      expect(canConnectJacks(`${from}.out.verdict_stopped`, 'keeper:lead.in.inbox', utils), from).toEqual({ ok: true })
    }
    expect(canConnectJacks('domain:tasks.out.verdict_stopped', 'keeper:lead.in.inbox', utils))
      .toEqual({ ok: false, reason: 'invalid_from_jack' })
  })

  it('validates slugs strictly', () => {
    expect(validatePatchSlug('build-review-1')).toBe(true)
    expect(validatePatchSlug('')).toBe(false)
    expect(validatePatchSlug('Build_Upper')).toBe(false)
    expect(validatePatchSlug('-leading')).toBe(false)
    expect(validatePatchSlug('a'.repeat(65))).toBe(false)
  })

  it('lets a cable start at each moment of an approval, from a Keeper or a group', () => {
    expect(canConnectJacks('keeper:dev-1.out.approval_requested', 'keeper:lead.in.inbox', utils)).toEqual({ ok: true })
    expect(canConnectJacks('group:builders.out.approval_approved', 'keeper:lead.in.inbox', utils)).toEqual({ ok: true })
    expect(canConnectJacks('keeper:dev-1.out.approval_rejected', 'group:reviewers.in.dispatch_one', utils)).toEqual({ ok: true })
    // No other kind of module has the ports.
    expect(canConnectJacks('domain:tasks.out.approval_requested', 'keeper:lead.in.inbox', utils)).toEqual({
      ok: false,
      reason: 'invalid_from_jack',
    })
    expect(canConnectJacks('tool:Bash.out.approval_requested', 'keeper:lead.in.inbox', utils)).toEqual({
      ok: false,
      reason: 'invalid_from_jack',
    })
  })

  it('enforces closed-sum jack compatibility including tools, bidirectional addons, and cycle rules', () => {
    // Valid tool -> addon refresh & act (in.act requires admin authority when specified)
    expect(canConnectJacks('tool:masc_transition.out.succeeded', 'addon:run1/wkbl.in.refresh', utils)).toEqual({ ok: true })
    expect(canConnectJacks('tool:masc_lane_act.out.failed', 'addon:run1/wkbl.in.act:publish_card', utils, [], { isAdmin: true })).toEqual({ ok: true })
    expect(canConnectJacks('tool:masc_lane_act.out.failed', 'addon:run1/wkbl.in.act:publish_card', utils, [], { isAdmin: false })).toEqual({
      ok: false,
      reason: 'operator_authority_required',
    })
    expect(canConnectJacks('addon:run1/wkbl.out.action_completed:publish_card', 'group:reviewers.in.dispatch_one', utils)).toEqual({ ok: true })

    // Output-only targets rejected
    expect(canConnectJacks('domain:tasks.out.task_submitted', 'tool:masc_transition.in.inbox', utils)).toEqual({
      ok: false,
      reason: 'output_only_target',
    })
    expect(canConnectJacks('group:builders.out.task_submitted', 'domain:tasks.in.trigger', utils)).toEqual({
      ok: false,
      reason: 'output_only_target',
    })

    // Invalid quorum, undeclared utility/slot/branch
    expect(canConnectJacks('domain:tasks.out.all', 'group:reviewers.in.quorum:0', utils)).toEqual({
      ok: false,
      reason: 'invalid_quorum',
    })
    expect(canConnectJacks('domain:tasks.out.all', 'utility:missing.in.trigger', utils)).toEqual({
      ok: false,
      reason: 'undeclared_utility',
    })
    expect(canConnectJacks('utility:verdict-switch.out.branch:missing', 'keeper:a.in.inbox', utils)).toEqual({
      ok: false,
      reason: 'undeclared_switch_branch',
    })

    // Duplicate cable rejected
    const existing: PatchbayCable[] = [
      {
        id: 'c1',
        fromJack: 'utility:review-gate.out.fire',
        toJack: 'utility:release-gate.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      },
      {
        id: 'c2',
        fromJack: 'utility:release-gate.out.fire',
        toJack: 'utility:verdict-switch.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      },
    ]
    expect(
      canConnectJacks('utility:review-gate.out.fire', 'utility:release-gate.in.trigger', utils, existing),
    ).toEqual({ ok: false, reason: 'duplicate_cable' })

    // 0-delay combinational utility cycle rejected (self & 3-node)
    expect(
      canConnectJacks('utility:review-gate.out.fire', 'utility:review-gate.in.trigger', utils, existing),
    ).toEqual({ ok: false, reason: 'combinational_cycle' })
    expect(
      canConnectJacks('utility:verdict-switch.out.branch:ok', 'utility:review-gate.in.trigger', utils, existing),
    ).toEqual({ ok: false, reason: 'combinational_cycle' })

    // Async Keeper/Group turn-boundary feedback cycles ARE allowed, while turnless addon/utility cycles are rejected.
    const loopFixture: PatchbayCable[] = [
      {
        id: 'g1',
        fromJack: 'group:builders.out.task_submitted',
        toJack: 'group:reviewers.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
      },
      {
        id: 'k1',
        fromJack: 'keeper:dev-1.out.turn_closed',
        toJack: 'utility:review-gate.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      },
      {
        id: 'a1',
        fromJack: 'addon:run1/wkbl.out.summary',
        toJack: 'utility:review-gate.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      },
    ]
    expect(
      canConnectJacks('group:reviewers.out.verdict_rejected', 'group:builders.in.route_owner', utils, loopFixture),
    ).toEqual({ ok: true })
    expect(
      canConnectJacks('utility:review-gate.out.fire', 'keeper:dev-1.in.inbox', utils, loopFixture),
    ).toEqual({ ok: true })
    expect(
      canConnectJacks('utility:review-gate.out.fire', 'addon:run1/wkbl.in.refresh', utils, loopFixture),
    ).toEqual({ ok: false, reason: 'turnless_addon_cycle' })
    expect(
      canConnectJacks('addon:run1/wkbl.out.summary', 'addon:run1/wkbl.in.refresh', utils, []),
    ).toEqual({ ok: false, reason: 'turnless_addon_cycle' })

    // Cross-patch turnless addon cycle detection across enabled peer patches (utility IDs stay patch-scoped!).
    const peerEnabled: PatchbayPatch = {
      id: 'peer-a',
      name: 'Peer A',
      description: '',
      enabled: true,
      operatorAuthority: false,
      toml: '',
      walks: [],
      utilities: [{ id: 'review-gate', kind: 'GATE', gate: 'true', branches: [] }],
      cables: [
        {
          id: 'p1',
          fromJack: 'addon:run1/b.out.summary',
          toJack: 'utility:review-gate.in.trigger',
          wake: 'NOW',
          whenFilter: 'any',
          excludeActor: false,
          gate: null,
        },
        {
          id: 'p2',
          fromJack: 'utility:review-gate.out.fire',
          toJack: 'addon:run1/a.in.refresh',
          wake: 'NOW',
          whenFilter: 'any',
          excludeActor: false,
          gate: null,
        },
      ],
    }
    expect(
      canConnectJacks('addon:run1/a.out.summary', 'addon:run1/b.in.refresh', utils, [], {
        isAdmin: true,
        peerEnabledPatches: [peerEnabled],
      }),
    ).toEqual({ ok: false, reason: 'turnless_addon_cycle' })
    // Disabled peer patch does NOT trigger a cross-patch cycle.
    expect(
      canConnectJacks('addon:run1/a.out.summary', 'addon:run1/b.in.refresh', utils, [], {
        isAdmin: true,
        peerEnabledPatches: [{ ...peerEnabled, enabled: false }],
      }),
    ).toEqual({ ok: true })
    // Same utility slug `review-gate` in candidate vs peer never falsely merges utility vertices!
    expect(
      canConnectJacks('addon:run1/a.out.summary', 'utility:review-gate.in.trigger', utils, [], {
        isAdmin: true,
        peerEnabledPatches: [peerEnabled],
      }),
    ).toEqual({ ok: true })

    // Domain source rejects foreign domain out ports
    expect(
      canConnectJacks('domain:tasks.out.verdict_approved', 'keeper:k1.in.inbox', utils),
    ).toEqual({ ok: false, reason: 'invalid_from_jack' })
  })

  it('scopes panel jacks and the loops through them to the patch that declares the seats', () => {
    const input: PatchbayUtility = { id: 'ask', kind: 'PANEL_INPUT', panelPreset: 'show', branches: [], gate: null }
    const output: PatchbayUtility = { id: 'answer', kind: 'PANEL_OUTPUT', panelPreset: 'show', branches: [], gate: null }
    const seats = [input, output]
    const patch = makePatchFixture({ operatorAuthority: true }).patches[0]!
    const back = { ...patch.cables[0]!, whenFilter: 'any', fromJack: 'panel:show.out.settled', toJack: 'addon:run1/a.in.refresh' }
    const copy = { ...patch, utilities: seats, mounted: ['panel:show'], cables: [back] }
    const source = 'addon:run1/a.out.summary'
    const target = 'panel:show.in.deliberate'
    expect(canConnectJacks(source, target, seats, [], { peerEnabledPatches: [copy] })).toEqual({ ok: true })
    expect(canConnectJacks(source, target, seats, [back])).toEqual({ ok: false, reason: 'turnless_addon_cycle' })
    expect(canConnectJacks(source, target, [], [], { peerEnabledPatches: [copy] })).toEqual({ ok: false, reason: 'undeclared_panel' })
    expect(removeUtilityFromPatch(copy, 'ask')).toBe(copy)
    expect(removeUtilityFromPatch(copy, 'answer')).toBe(copy)
  })

  it('accepts only the declared inputs of each model step in its own graph', () => {
    const base = { panelPreset: 'flow', gate: null, branches: [] }
    const modelSeat = { order: null, instructions: 'Read this.', webTools: false, maxOutputTokens: null, timeoutS: null }
    const steps: PatchbayUtility[] = [
      { ...base, id: 'input', kind: 'PANEL_INPUT' },
      { ...base, id: 'answer', kind: 'MODEL', modelSeat },
      { ...base, id: 'rewrite', kind: 'MODEL', modelSeat },
      { ...base, id: 'collect', kind: 'COLLECT', minAnswered: 2 },
      { ...base, id: 'other', kind: 'COLLECT', minAnswered: 1 },
      { ...base, id: 'compare', kind: 'COMPARE', modelSeat },
      { ...base, id: 'output', kind: 'PANEL_OUTPUT' },
      { ...base, id: 'foreign', kind: 'MODEL', modelSeat, panelPreset: 'another' },
    ]
    const out = (id: string) => `utility:${id}.out.fire`
    const into = (id: string) => `utility:${id}.in.trigger`
    const link = (from: string, to: string) => newCable([], out(from), into(to))
    const connect = (from: string, to: string, cables: PatchbayCable[] = []) =>
      canConnectJacks(out(from), into(to), steps, cables)
    for (const [target, sources] of [
      ['rewrite', ['input', 'answer', 'collect', 'compare']],
      ['collect', ['input', 'answer', 'compare']],
      ['compare', ['collect']],
      ['output', ['answer', 'compare', 'collect']],
    ] as const) {
      for (const source of sources) expect(connect(source, target)).toEqual({ ok: true })
    }
    for (const [from, to] of [
      ['input', 'output'], ['input', 'compare'], ['answer', 'compare'], ['compare', 'input'],
      ['collect', 'other'], ['output', 'answer'], ['foreign', 'collect'], ['answer', 'answer'],
    ] as const) {
      expect(connect(from, to)).toEqual({ ok: false, reason: 'incompatible_module_port' })
    }
    expect(connect('compare', 'collect', [link('input', 'collect'), link('answer', 'collect')])).toEqual({ ok: true })
    expect(connect('collect', 'compare', [link('compare', 'collect')])).toEqual({ ok: false, reason: 'combinational_cycle' })
    expect(connect('answer', 'collect', [link('answer', 'collect')])).toEqual({ ok: false, reason: 'duplicate_cable' })
    for (const target of ['rewrite', 'compare', 'output']) {
      expect(connect('other', target, [link('collect', target)])).toEqual({ ok: false, reason: 'input_already_connected' })
    }
    expect(canConnectJacks(out('input'), into('answer'), steps, [], { isAdmin: false }))
      .toEqual({ ok: false, reason: 'operator_authority_required' })
    expect(canConnectJacks(out('answer'), 'keeper:k.in.inbox', steps))
      .toEqual({ ok: false, reason: 'incompatible_module_port' })
  })

  it('accepts task_created from the owners that accept task_submitted', () => {
    for (const owner of ['keeper:coordinator', 'group:builders', 'domain:tasks']) {
      expect(canConnectJacks(`${owner}.out.task_created`, 'group:workers.in.dispatch_one', utils)).toEqual({ ok: true })
      expect(canConnectJacks(`${owner}.out.task_created`, 'keeper:k1.in.inbox', utils)).toEqual({ ok: true })
    }
    expect(
      canConnectJacks('domain:verifier.out.task_created', 'keeper:k1.in.inbox', utils),
    ).toEqual({ ok: false, reason: 'invalid_from_jack' })
  })

  it('renders canonical TOML supporting tool:, addon in.refresh/in.act:, escaping, and forcing operator_authority = true on in.act', () => {
    const patch: PatchbayPatch = {
      id: 'tool-addon-patch',
      name: 'Tool "Quote" \\ Loop',
      description: 'line1\nline2',
      enabled: true,
      operatorAuthority: false, // Promoted to true: a cable targets in.act.
      toml: '',
      walks: [],
      utilities: [
        { id: 'g1', kind: 'GATE', gate: 'approval_clear', branches: [] },
        { id: 's1', kind: 'SWITCH', gate: null, branches: ['ok=verdict:approved'] },
      ],
      cables: [
        {
          id: 'c-refresh',
          fromJack: 'tool:masc_transition.out.succeeded',
          toJack: 'addon:run1/wkbl.in.refresh',
          wake: 'NOW',
          whenFilter: 'any',
          excludeActor: false,
          gate: null,
        },
        {
          id: 'c-act',
          fromJack: 'addon:run1/wkbl.out.action_completed:publish_card',
          toJack: 'addon:run1/pub.in.act:notify',
          wake: 'AT_TICK',
          whenFilter: 'has_ref:addon_output',
          excludeActor: true,
          gate: 'group_has_idle:reviewers',
        },
      ],
    }

    const toml = renderPatchToml(patch)
    expect(toml).toContain('[patch]')
    // Never emit `id =` inside [patch] header (id lives only in [[utilities]]/[[cables]]).
    const patchHeader = toml.split('[[utilities]]')[0] ?? ''
    expect(patchHeader).not.toMatch(/^id = /m)
    expect(toml).toContain('name = "Tool \\"Quote\\" \\\\ Loop"')
    expect(toml).toContain('description = "line1\\nline2"')
    expect(toml).toContain('operator_authority = true')
    expect(toml).toContain('from = "tool:masc_transition.out.succeeded"')
    expect(toml).toContain('to = "addon:run1/wkbl.in.refresh"')
    expect(toml).toContain('from = "addon:run1/wkbl.out.action_completed:publish_card"')
    expect(toml).toContain('to = "addon:run1/pub.in.act:notify"')
    expect(toml).toContain('wake = "at_tick"')
    expect(toml).toContain('gate = "group_has_idle:reviewers"')
    expect(patchRequiresOperatorAuthority(patch)).toBe(true)

    // Without the in.act cable, operator_authority stays false.
    const refreshOnly: PatchbayPatch = { ...patch, cables: [patch.cables[0]!] }
    expect(patchRequiresOperatorAuthority(refreshOnly)).toBe(false)
    expect(renderPatchToml(refreshOnly)).toContain('operator_authority = false')
  })

  it('writes back the walks it read', () => {
    const patch: PatchbayPatch = {
      id: 'with-walk',
      name: 'With walk',
      description: '',
      enabled: false,
      operatorAuthority: false,
      toml: '',
      utilities: [],
      walks: [
        {
          id: 'imp-guest',
          keeper: 'imp',
          tools: ['masc_web_search'],
          memory: 'none',
          review: 'imp-guest-check',
          sites: ['docs.example.com', 'news.example.com'],
          runtime: 'quick',
          instructions: 'Answer "briefly".',
        },
        { id: 'imp-guest-check', keeper: 'imp', tools: [], memory: 'digest', review: null, sites: [], runtime: null, instructions: '' },
      ],
      cables: [],
    }
    // The server writes these two walks as this file, key for key
    // (test_patchbay_core reads the same file). A key the editor leaves out is
    // read back as its default: a walk saved without `memory` forgets, and one
    // saved without `review` is no longer reviewed.
    const written = readFileSync(
      resolve(dirname(fileURLToPath(import.meta.url)), '../../../test/fixtures/patchbay-walks-written.toml'),
      'utf8',
    )
    expect(renderPatchToml(patch)).toContain(`\n${written}`)
    expect(renderPatchToml({ ...patch, walks: [] })).not.toContain('[[walks]]')
  })

  it('allows a second writer or effect selection on the same path without crossing Keepers', () => {
    for (const [out, into, whenFilter] of [
      ['connector_message', 'connector_turn', 'writer:linked_person'],
      ['connector_answer', 'connector_reply', 'writer:guest'],
      ['tool_input', 'tool_run', 'effect:runs_code'],
    ] as const) {
      const fromJack = `keeper:imp.out.${out}`
      const toJack = `keeper:imp.in.${into}`
      const wired: PatchbayCable[] = [{
        id: 'first', fromJack, toJack, whenFilter, wake: 'NOW', gate: null, excludeActor: false,
      }]
      expect(canConnectJacks(fromJack, toJack, [], wired, { isAdmin: true }).ok).toBe(true)
      expect(canConnectJacks(fromJack, `keeper:other.in.${into}`, [], wired, { isAdmin: true }).ok).toBe(false)
    }
  })

  // As `Patchbay_toml.to_toml_string`: the server refuses an answer cable that does not say who reviews it.
  it('keeps authority on a declared guest list until removed, independently of route validity', () => {
    const access = { editable: true, deletable: true, owner: { id: 'u', mine: true } }
    const authority = (fromJack: string, toJack: string, whenFilter = 'writer:guest;slack_mention:C123:U123') =>
      patchRequiresOperatorAuthority({ access, operatorAuthority: false, cables: [{
        id: 'settings', fromJack, toJack, whenFilter, wake: 'NOW', gate: null, excludeActor: false,
      }] })
    const source = 'keeper:imp.out.connector_message'
    const turn = 'keeper:imp.in.connector_turn'
    expect(authority(source, turn)).toBe(true)
    expect(authority(source, turn, 'writer:guest')).toBe(false)
    expect(authority('keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply')).toBe(true)
    expect(authority(source, turn, 'any;slack_mention:C123:')).toBe(true)
    expect(authority('addon:run1/wkbl.out.connector_message', 'keeper:imp.in.inbox',
      'goal:not-a-writer;slack_mention:C123:U123')).toBe(false)
  })

  it('writes who reviews a connector answer cable, and nothing of it on another cable', () => {
    const answer = {
      id: 'guest-out', fromJack: 'keeper:imp.out.connector_answer', toJack: 'keeper:imp.in.connector_reply',
      wake: 'NOW' as const, whenFilter: 'any', excludeActor: false, gate: null,
    }
    const patch: PatchbayPatch = {
      id: 'guests', name: 'Guests', description: '', enabled: false, operatorAuthority: true, toml: '',
      utilities: [], walks: [], cables: [{ ...answer, review: 'check' }],
    }
    expect(renderPatchToml(patch)).toContain([
      'from = "keeper:imp.out.connector_answer"',
      'to = "keeper:imp.in.connector_reply"',
      'wake = "now"',
      'when = "any"',
      'exclude_actor = false',
      'review = "check"',
    ].join('\n'))
    for (const unreviewed of [answer, { ...answer, review: null }]) {
      expect(renderPatchToml({ ...patch, cables: [unreviewed] })).toContain('review = ""')
    }
    const message = { ...answer, fromJack: 'keeper:imp.out.connector_message', toJack: 'keeper:imp.in.connector_turn' }
    expect(renderPatchToml({ ...patch, cables: [message] })).not.toContain('review =')
  })

  it('derives concise plain-Korean flow summary chips collapsing 1-to-1 GATE passthroughs', () => {
    const snap = makePatchFixture()
    const patch = snap.patches[0]!
    const chips = buildFlowSummaryChips(patch.cables, snap.groups, patch.utilities)
    // submit-to-gate + gate-to-review collapses into one readable end-to-end chip!
    const gateChain = chips.find((c) => c.cableIds.includes('submit-to-gate'))
    expect(gateChain?.cableIds).toEqual(['submit-to-gate', 'gate-to-review'])
    expect(gateChain?.label).toContain('작업 제출')
    expect(gateChain?.label).toContain('구성원 1명')
    expect(chips.every((c) => c.cableIds.length >= 1)).toBe(true)
  })

  it('round-trips structured Korean Gate and Filter dropdown DSL codecs cleanly', () => {
    // Gate codecs (including not(...) inversion and custom fallback)
    expect(encodeGateExpr(parseGateExpr('group_has_idle:reviewers'))).toBe('group_has_idle:reviewers')
    expect(parseGateExpr('not(group_has_idle:reviewers)')).toMatchObject({
      kind: 'group_has_idle',
      negated: true,
      groupId: 'reviewers',
    })
    expect(encodeGateExpr(parseGateExpr('not(approval_clear)'))).toBe('not(approval_clear)')
    expect(parseGateExpr('goal_phase:g-alpha=executing')).toMatchObject({
      kind: 'goal_phase',
      goalId: 'g-alpha',
      phase: 'executing',
      negated: false,
    })
    expect(encodeGateExpr(parseGateExpr('goal_phase:g-alpha=verifying'))).toBe('goal_phase:g-alpha=verifying')
    // The server reads these seven names and no other spelling, so the editor offers exactly them.
    expect(GOAL_PHASE_OPTIONS.map((opt) => opt.value)).toEqual([
      'executing',
      'verifying',
      'awaiting_confirmation',
      'blocked',
      'paused',
      'completed',
      'dropped',
    ])
    expect(
      encodeGateExpr({ ...parseGateExpr('approval_clear'), kind: 'goal_phase', goalId: 'g-alpha' }),
    ).toBe('goal_phase:g-alpha=executing')
    expect(humanGateLabel('goal_phase:g-alpha=awaiting_confirmation')).toBe('목표 g-alpha가 확인 대기 단계일 때')
    expect(encodeGateExpr(parseGateExpr('true'), true)).toBeNull()
    expect(parseGateExpr('all(approval_clear,group_has_idle:reviewers)').kind).toBe('custom')
    expect(encodeGateExpr(parseGateExpr('all(approval_clear,group_has_idle:reviewers)'))).toBe(
      'all(approval_clear,group_has_idle:reviewers)',
    )

    // Filter codecs
    expect(encodeFilterExpr(parseFilterExpr('any'))).toBe('any')
    expect(encodeFilterExpr(parseFilterExpr('verdict:approved'))).toBe('verdict:approved')
    expect(encodeFilterExpr(parseFilterExpr('has_ref:goal'))).toBe('has_ref:goal')
    expect(parseFilterExpr('tool:masc_transition')).toMatchObject({ kind: 'tool', value: 'masc_transition' })
    expect(encodeFilterExpr(parseFilterExpr('goal:g-alpha'))).toBe('goal:g-alpha')
    expect(parseFilterExpr('custom_expr').kind).toBe('custom')
  })

  it('classifies honest 4-state temporal flow (live / warm / standby / blocked) without 24/7 fake beads', () => {
    const nowSec = 1_700_000_000
    const baseCable: PatchbayCable = {
      id: 'c',
      fromJack: 'domain:tasks.out.task_submitted',
      toJack: 'group:builders.in.dispatch_one',
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
      lastSubjectKey: null,
      lastFiredAt: null,
    }

    // Never fired -> standby
    expect(classifyCableTemporalState(baseCable, 'trigger', 'open', { nowSec, hasNewDispatch: false, fromJackSilent: false })).toBe('standby')
    // Fired within 45s window -> live
    expect(
      classifyCableTemporalState(
        { ...baseCable, lastFiredAt: nowSec - LIVE_SIGNAL_WINDOW_SEC },
        'trigger',
        'open',
        { nowSec, hasNewDispatch: false, fromJackSilent: false },
      ),
    ).toBe('live')
    // Fired 46s ago -> warm (static colored curve, NO moving beads!)
    expect(
      classifyCableTemporalState(
        { ...baseCable, lastFiredAt: nowSec - (LIVE_SIGNAL_WINDOW_SEC + 1) },
        'trigger',
        'open',
        { nowSec, hasNewDispatch: false, fromJackSilent: false },
      ),
    ).toBe('warm')
    // A newly observed dispatch can be active even when the timestamp is old
    expect(classifyCableTemporalState(baseCable, 'trigger', 'open', { nowSec, hasNewDispatch: true, fromJackSilent: false })).toBe('live')
    // Closed gate -> blocked even with pulse/recent fire
    expect(
      classifyCableTemporalState(
        { ...baseCable, lastFiredAt: nowSec - 2 },
        'gate',
        'closed',
        { nowSec, hasNewDispatch: true, fromJackSilent: false },
      ),
    ).toBe('blocked')

    expect(formatRelativeTimeKo(nowSec - 2, nowSec)).toBe('방금 전')
    expect(formatRelativeTimeKo(nowSec - 18, nowSec)).toBe('18초 전')
    expect(formatRelativeTimeKo(nowSec - 180, nowSec)).toBe('3분 전')
    expect(formatLastActivityKo({ ...baseCable, lastSubjectKey: 'task-42', lastFiredAt: nowSec - 18 }, nowSec)).toBe(
      '마지막 통과: task-42 · 18초 전',
    )
  })

  it('scopes measurements to the selected group even when another group shares the same output and receiver', () => {
    const snap = makePatchFixture()
    const original = snap.patches[0]!
    const route = (group: string) => ({
      ...original.cables[0]!, id: group, fromJack: 'domain:goals.out.measured',
      toJack: 'keeper:analyst.in.inbox', whenFilter: 'group_goals:' + group,
    })
    const unrelated = {
      ...route('other'), fromJack: 'goal:other.out.measured', whenFilter: 'any',
    }
    const patch = { ...original, utilities: [], cables: [route('builders'), route('reviewers'), unrelated] }
    const read = { groups: snap.groups, refusedGroups: [] }
    const visible = (id: string) => filterPatchByGoal(patch, read, id).visibleCables.map(c => c.id)
    expect(visible('g-alpha')).toEqual(['builders', 'reviewers'])
    expect(visible('g-beta')).toEqual(['reviewers'])
    expect(visible('other')).toEqual(['other'])
    expect(visible('g-missing')).toEqual([])
    const remaining = snap.groups.filter(group => group.id !== 'reviewers')
    expect(filterPatchByGoal(patch, { groups: remaining, refusedGroups: [] }, 'g-beta').visibleCables).toEqual([])
    const beforeRead = filterPatchByGoal(patch, { groups: [], refusedGroups: undefined }, 'g-beta')
    expect(beforeRead.visibleCables.map(c => c.id)).toEqual(['builders', 'reviewers'])
    const refused = {
      groups: remaining, refusedGroups: [{ idOrFile: 'reviewers', reason: 'invalid_toml', detail: null }],
    }
    const unread = filterPatchByGoal(patch, refused, 'g-beta')
    expect(unread.visibleCables.map(c => c.id)).toEqual(['reviewers'])
    expect(unread.activeModuleKeys?.has('group:reviewers')).toBe(false)
    expect(unread.activeModuleKeys?.has('domain:goals')).toBe(false)

    const incoming = { ...route('reviewers'), toJack: 'utility:split.in.trigger' }
    const forward = { ...route('pass'), fromJack: 'utility:split.out.branch:maybe', whenFilter: 'any' }
    const restricted = { ...forward, id: 'restricted', fromJack: 'utility:split.out.branch:scoped' }
    const other = { ...forward, id: 'unrelated', fromJack: 'domain:tasks.out.task_created' }
    const split = {
      ...patch, cables: [forward, restricted, other, incoming],
      utilities: [{ id: 'split', kind: 'SWITCH', gate: null, branches: ['maybe=any', 'scoped=group_goals:builders'] }],
    } satisfies PatchbayPatch
    const pending = filterPatchByGoal(split, refused, 'g-beta')
    expect(pending.visibleCables).toEqual([forward, incoming])
    const recovered = filterPatchByGoal(split, read, 'g-beta')
    expect(recovered.visibleCables).toEqual([forward, incoming])
    expect(recovered.activeModuleKeys?.has('keeper:analyst')).toBe(true)
    expect(recovered.activeModuleKeys?.has('domain:tasks')).toBe(false)
  })

  it('classifies signal kinds, evaluates gate expressions, and filters cables by focused Goal', () => {
    const snap = makePatchFixture()
    const patch = snap.patches[0]!
    expect(classifyCableSignal(patch.cables[0]!, patch.utilities)).toBe('gate')
    expect(classifyCableSignal(patch.cables[3]!, patch.utilities)).toBe('tool')
    expect(classifyCableSignal(patch.cables[4]!, patch.utilities)).toBe('gate')

    expect(evaluateGateState('group_has_idle:reviewers', { groups: snap.groups })).toBe('open')
    expect(evaluateGateState('not(group_has_idle:reviewers)', { groups: snap.groups })).toBe('closed')
    expect(
      evaluateGateState('all(approval_clear,goal_phase:g-alpha=executing)', {
        groups: snap.groups,
        goalPhases: new Map([['g-alpha', 'Executing']]),
      }),
    ).toBe('open')

    const scoped = filterPatchByGoal(patch, { groups: snap.groups, refusedGroups: [] }, 'g-beta')
    expect(scoped.activeModuleKeys?.has('group:reviewers')).toBe(true)
    expect(scoped.visibleCables.some((c) => c.id === 'gate-to-review')).toBe(true)
  })
})
