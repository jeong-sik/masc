/**
 * The list's read of the patches: which end of a lane test each module kind the server names becomes.
 * The network is replaced by the answer under test; the decode is the real one.
 */
import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { LanesPatchLinksQuery } from '../../__generated__/LanesPatchLinksQuery.graphql'
import type { CableEnd } from './lane-patch-reach'

const fetchRelayQuery = vi.fn()
vi.mock('../../core/relay-environment', () => ({
  fetchRelayQuery: (...args: unknown[]): unknown => fetchRelayQuery(...args),
}))
vi.mock('./patchbay-relay', () => ({ getPatchbayEnvironment: () => ({}) }))

import { readLanePatchLinks } from './lanes-patch-links'

type WireCable = LanesPatchLinksQuery['response']['patchbay']['patches'][number]['cables'][number]
type WireModule = WireCable['from']['module']
type ModuleKind = Exclude<WireModule['kind'], '%future added value'>

const NO_IDS = { name: null, runId: null, installationId: null }
const OUTSIDE: CableEnd = { kind: 'outside' }

/**
 * One module of each kind as the server answers it, and the end it must become. Keyed by the generated
 * enum, so a kind the server adds stops the type check here as it does in the decode.
 */
const MODULE_BY_KIND: Readonly<Record<ModuleKind, readonly (readonly [Omit<WireModule, 'kind'>, CableEnd])[]>> = {
  KEEPER: [[{ ...NO_IDS, name: 'alice' }, { kind: 'keeper', name: 'alice' }]],
  GROUP: [[{ ...NO_IDS, name: 'makers' }, { kind: 'group', id: 'makers' }]],
  ADDON: [[{ name: null, runId: 'run-1', installationId: 'inst-9' }, { kind: 'addon', runId: 'run-1', installationId: 'inst-9' }]],
  GOAL: [
    [{ ...NO_IDS, name: 'g-1' }, { kind: 'goal', goalId: 'g-1' }],
    // Every Goal at once (`domain:goals`) carries no name and belongs to no single lane.
    [NO_IDS, OUTSIDE],
  ],
  TASKS: [[NO_IDS, OUTSIDE]],
  VERIFIER: [[NO_IDS, OUTSIDE]],
  FUSION: [[{ ...NO_IDS, name: 'panel' }, OUTSIDE]],
  BOARD: [[NO_IDS, OUTSIDE], [{ ...NO_IDS, name: 'general' }, OUTSIDE]],
  SCHEDULE: [[{ ...NO_IDS, name: 'nightly' }, OUTSIDE]],
  CONNECTOR: [[{ ...NO_IDS, name: 'mail' }, OUTSIDE]],
  TOOL: [[{ ...NO_IDS, name: 'search' }, OUTSIDE]],
  ARTIFACTS: [[NO_IDS, OUTSIDE]],
  CANDLE: [[NO_IDS, OUTSIDE]],
  UTILITY: [[{ ...NO_IDS, name: 'gate-1' }, OUTSIDE]],
}

const KEEPER_SINK: WireModule = { ...NO_IDS, kind: 'KEEPER', name: 'qa' }

function cableOf(id: string, source: WireModule, sink: WireModule): WireCable {
  return {
    id,
    fromJack: `${id}.out.all`,
    fromJackProduced: true,
    toJack: `${id}.in.inbox`,
    from: { module: source, port: 'ALL' },
    to: { module: sink },
    wake: 'NOW',
    whenFilter: 'any',
    excludeActor: false,
    gate: null,
    lastSubjectKey: null,
    lastFiredAt: null,
  }
}

function answerWith(cables: readonly WireCable[]): void {
  const response: LanesPatchLinksQuery['response'] = {
    patchbay: {
      aiCoverAvailable: false,
      refusedPatches: [],
      patches: [{ id: 'p-1', name: 'p-1', enabled: true, archetype: null, mounted: [], cables }],
      state: { __typename: 'PatchbayStateAbsent', absent: true },
    },
  }
  fetchRelayQuery.mockResolvedValue({ ok: true, value: response })
}

const read = () => readLanePatchLinks(new AbortController().signal)

describe("the list's read of the patches: the module at each end of a cable", () => {
  beforeEach(() => {
    fetchRelayQuery.mockReset()
  })

  it('turns every module kind the server names into the end a lane test holds, at either end', async () => {
    const rows = (Object.keys(MODULE_BY_KIND) as ModuleKind[]).flatMap((kind) =>
      MODULE_BY_KIND[kind].map(([fields, end], n) => ({ id: `${kind}-${n}`, module: { ...fields, kind }, end })))
    answerWith(rows.flatMap((row) => [
      cableOf(`${row.id}-source`, row.module, KEEPER_SINK),
      cableOf(`${row.id}-sink`, KEEPER_SINK, row.module),
    ]))
    const res = await read()
    if (!res.ok) throw new Error(res.error.message)
    const decoded = new Map(res.value.patches.flatMap((patch) => patch.cables).map((cable) => [cable.id, cable.ends]))
    const qa: CableEnd = { kind: 'keeper', name: 'qa' }
    for (const row of rows) {
      expect([row.id, decoded.get(`${row.id}-source`)]).toEqual([row.id, { source: row.end, sink: qa }])
      expect([row.id, decoded.get(`${row.id}-sink`)]).toEqual([row.id, { source: qa, sink: row.end }])
    }
  })

  it('carries what narrows a cable as the server answered it', async () => {
    answerWith([
      cableOf('open', KEEPER_SINK, KEEPER_SINK),
      { ...cableOf('narrowed', KEEPER_SINK, KEEPER_SINK), whenFilter: 'goal:g-1', excludeActor: true, gate: 'approval_clear' },
    ])
    const res = await read()
    if (!res.ok) throw new Error(res.error.message)
    const settings = res.value.patches.flatMap((patch) => patch.cables).map((cable) => [cable.id, cable.whenFilter, cable.excludeActor, cable.gate])
    expect(settings).toEqual([
      ['open', 'any', false, null],
      ['narrowed', 'goal:g-1', true, 'approval_clear'],
    ])
  })

  it.each<readonly [string, WireModule, string]>([
    ['a Keeper without a name', { ...NO_IDS, kind: 'KEEPER' }, 'A Keeper module carries no name'],
    ['a group without a name', { ...NO_IDS, kind: 'GROUP' }, 'A group module carries no name'],
    ['an Add-on without its run', { name: null, runId: null, installationId: 'inst-9', kind: 'ADDON' }, 'An Add-on module carries no run or no installation'],
    ['an Add-on without its installation', { name: null, runId: 'run-1', installationId: null, kind: 'ADDON' }, 'An Add-on module carries no run or no installation'],
    ['a kind this build does not know', { ...NO_IDS, kind: 'PLUGIN' as WireModule['kind'] }, 'Unknown PatchbayModuleKind: PLUGIN'],
  ])('refuses the whole answer for %s, at either end', async (_what, module, message) => {
    answerWith([cableOf('bad-source', module, KEEPER_SINK)])
    const atSource = await read()
    expect(atSource.ok ? null : [atSource.error.kind, atSource.error.message]).toEqual(['decode', message])
    answerWith([cableOf('bad-sink', KEEPER_SINK, module)])
    const atSink = await read()
    expect(atSink.ok ? null : [atSink.error.kind, atSink.error.message]).toEqual(['decode', message])
  })
})
