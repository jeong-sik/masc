import { describe, expect, it } from 'vitest'
import { layoutMemoryDependencies } from './memory-dependency-layout'
import { buildWorldAtlasPacket, isWorldAtlasPacket, packWorldAtlasRequest, unpackWorldAtlasBundles, unpackWorldAtlasLayout } from './world-memory-atlas-packet'
import { indexWorldMemoryBundles } from './world-memory-bundles'
import {
  buildCategoryDistribution,
  buildKeeperCategoryGraphLayout,
  buildKeeperMergePipelineLayout,
  buildKeeperMergeVelocityData,
  buildWorldRelationGraphLayout,
  computeWorldFlowBucketSizeSec,
  decodeWorldMemoryEdges,
  generateMemoryMermaid,
  matchesWorldFlowBrushRange,
  parseActivityEventKind,
  parseStructuredDiffEntry,
  parseWorldEdgeKind,
  prepareWorldRelationGraph,
  type KeeperGraphEvent,
  type KeeperGraphFact,
  type MemoryGraphLayout,
} from './memory-graph-model'

function observedLayout(layout: MemoryGraphLayout) {
  return { ...layout, edges: layout.edges.map(edge => ({
    id: edge.id, fromId: edge.fromId, toId: edge.toId, kind: edge.kind, label: edge.label,
    reason: edge.reason, ...edge.replacementRevision && { replacementRevision: edge.replacementRevision },
    tone: edge.tone, dashed: edge.dashed, pathD: edge.pathD, pathBounds: edge.pathBounds,
    labelX: edge.labelX, labelY: edge.labelY,
  })) }
}

const BASE_FACTS: readonly KeeperGraphFact[] = [
  {
    memoryId: 'sha256:0001aaaa',
    claim: 'Stacked PRs must use gh stack rebase with force-with-lease',
    category: 'validated_approach',
    origin: 'librarian',
    firstSeen: 1_794_600_000,
    lastSeen: 1_794_700_000,
    retrievedCount: 5,
    basis: { kind: 'observed' },
    revisedFrom: ['sha256:0000prev'],
    mergedFrom: ['sha256:000a1111', 'sha256:000b2222'],
  },
  {
    memoryId: 'sha256:0002bbbb',
    claim: 'Wire schemas stay strictly additive across rollout waves',
    category: 'constraint',
    origin: 'authored',
    firstSeen: 1_794_650_000,
    lastSeen: 1_794_700_100,
    retrievedCount: 2,
    basis: {
      kind: 'derived',
      derivations: [{ ruleId: 'compat_rule', premiseIds: ['sha256:0001aaaa'] }],
    },
    revisedFrom: [],
    mergedFrom: [],
  },
]

const BASE_EVENTS: readonly KeeperGraphEvent[] = [
  {
    identity: 'ev-1',
    recordedAt: 1_794_680_000,
    revision: 45,
    kind: 'absorbed',
    before: [
      { memoryId: 'sha256:000a1111', claim: 'Raw merge note A' },
      { memoryId: 'sha256:000b2222', claim: 'Raw merge note B' },
    ],
    after: [{ memoryId: 'sha256:0001aaaa', claim: BASE_FACTS[0]!.claim }],
    reason: 'Consolidated duplicate workflow notes',
  },
  {
    identity: 'ev-2',
    recordedAt: 1_794_695_000,
    revision: 46,
    kind: 'retracted',
    before: [{ memoryId: 'sha256:dead0000', claim: 'Legacy count cap' }],
    after: [],
    reason: 'Superseded by declarative lifecycle',
  },
]

describe('memory-graph-model', () => {
  it('keeps dated ticks and undated identities separate', () => {
    const events = [
      { ...BASE_EVENTS[0]!, recordedAt: 253402300799.75 },
      { ...BASE_EVENTS[1]!, recordedAt: 1e18 },
    ]
    expect(buildKeeperMergeVelocityData(events)[0]).toEqual([253402300799.75])
    const graph = buildKeeperMergePipelineLayout({ keeper: 'atlas', events })
    const event = graph.nodes.find(n => n.kind === 'event' && n.revision === 46)
    expect(event?.recordedAt).toBeNull()
    const facts = [{ ...BASE_FACTS[0]!, lastSeen: 253402300800 }]
    const category = buildKeeperCategoryGraphLayout({ keeper: 'atlas', facts, revision: 46 })
    expect(category.nodes.find(n => n.rawId === facts[0]!.memoryId)?.recordedAt).toBeNull()
  })

  it('groups coincident revisions at the original time so the brush still selects them', () => {
    const end = 253402300799.75
    const events = BASE_EVENTS.map(event => ({ ...event, recordedAt: end }))
    const sameRevision = BASE_EVENTS.map(event => ({ ...event, revision: 45 }))
    expect(buildKeeperMergeVelocityData(sameRevision)[0]).toEqual(sameRevision.map(e => e.recordedAt))
    const [times, created, merged, removed] = buildKeeperMergeVelocityData(events)
    expect(times).toEqual([end])
    expect([created, merged, removed]).toEqual([[0], [1], [1]])
    const graph = buildKeeperMergePipelineLayout({
      keeper: 'atlas', events, brushRange: { fromSec: times[0]!, toSec: times[0]! },
    })
    expect(graph.nodes.filter(node => node.kind === 'event')).toHaveLength(2)
  })

  it('strictly parses closed event and world edge kinds without silent defaults', () => {
    expect(parseActivityEventKind('absorbed')).toBe('absorbed')
    expect(parseActivityEventKind('relation_unavailable')).toBe('relation_unavailable')
    expect(parseActivityEventKind('invented_kind')).toBeNull()
    expect(parseWorldEdgeKind('refines')).toBe('refines')
    expect(parseWorldEdgeKind('contradicts')).toBe('contradicts')
    expect(parseWorldEdgeKind('similarity_guess')).toBeNull()
  })

  it('builds multi-cluster Keeper category & provenance layout with prior/invalidated clusters and Mermaid', () => {
    const layout = buildKeeperCategoryGraphLayout({
      keeper: 'atlas',
      revision: 48,
      facts: BASE_FACTS,
      pendingMoltCategories: ['constraint'],
      invalidations: [
        { memoryId: 'sha256:inv00001', claim: 'Stale derived note', missingPremiseIds: ['sha256:dead0000'] },
      ],
    })

    expect(layout.clusters.map((c) => c.label)).toContain('constraint')
    expect(layout.clusters.map((c) => c.label)).toContain('validated_approach')
    expect(layout.clusters.find((c) => c.label === 'constraint')?.pendingMolt).toBe(true)
    expect(layout.edges.some((e) => e.kind === 'derives')).toBe(true)
    expect(layout.edges.some((e) => e.kind === 'merges')).toBe(true)
    expect(layout.edges.some((e) => e.kind === 'revises')).toBe(true)
    expect(layout.edges.some((e) => e.kind === 'invalidated_premise' && e.dashed)).toBe(true)

    const mmd = generateMemoryMermaid(layout)
    expect(mmd).toContain('flowchart TD')
    expect(mmd).toContain('subgraph C0')
    expect(mmd).toContain('병합 흡수')
  })

  it('keeps cross-category live premises as active external references when filtered by category and filters invalidations', () => {
    const filtered = buildKeeperCategoryGraphLayout({
      keeper: 'atlas',
      revision: 48,
      facts: BASE_FACTS,
      categoryFilter: 'constraint',
      invalidations: [
        { memoryId: 'sha256:inv00001', claim: 'Unrelated broken fact', missingPremiseIds: ['sha256:dead0000'] },
        { memoryId: 'sha256:inv00002', claim: 'Related broken fact', missingPremiseIds: ['sha256:0000prev'] },
      ],
    })

    // Cross-category premise sha256:0001aaaa is still LIVE, so it must NOT be placed in cat:__prior ('consumed')
    const premiseNode = filtered.nodes.find((n) => n.rawId === 'sha256:0001aaaa')
    expect(premiseNode).toBeDefined()
    expect(premiseNode?.clusterId).toBe('cat:__external_live')
    expect(premiseNode?.status).toBe('retained')
    expect(premiseNode?.fullClaim).toBe(BASE_FACTS[0]!.claim)
    expect(filtered.nodes.some((node) => node.rawId === 'sha256:0000prev')).toBe(true)
    expect(filtered.nodes.filter((node) => node.status === 'invalidated').map((node) => node.rawId))
      .toEqual(['sha256:inv00002'])
  })

  it('builds Keeper merge pipeline and respects chart-brushing time filter', () => {
    const full = buildKeeperMergePipelineLayout({ keeper: 'atlas', events: BASE_EVENTS })
    expect(full.stats.mergesOrRevisions).toBe(1)
    expect(full.stats.conflictsOrInvalidations).toBe(1)
    expect(full.nodes.filter((n) => n.kind === 'event')).toHaveLength(2)

    const brushed = buildKeeperMergePipelineLayout({
      keeper: 'atlas',
      events: BASE_EVENTS,
      brushRange: { fromSec: 1_794_675_000, toSec: 1_794_685_000 },
    })
    expect(brushed.nodes.filter((n) => n.kind === 'event')).toHaveLength(1)

    const vel = buildKeeperMergeVelocityData(BASE_EVENTS)
    expect(vel[0]).toHaveLength(2)
    expect(vel[2]).toEqual([1, 0])
    expect(vel[3]).toEqual([0, 1])

    const dist = buildCategoryDistribution(BASE_FACTS, ['constraint'])
    expect(dist).toHaveLength(2)
    expect(dist.find((b) => b.category === 'constraint')?.derived).toBe(1)
  })

  it('decodes MVCC world edges, builds the World relation/conflict graph, and structures diff entries', () => {
    const edges = decodeWorldMemoryEdges({
      data: {
        edges: [
          { from_fact_id: 'wf-2', to_fact_id: 'wf-1', kind: 'refines', reason: 'Narrowed' },
          { from_fact_id: 'wf-2', to_fact_id: 'wf-3', kind: 'unknown_edge', reason: 'Ignored' },
        ],
      },
    })
    expect(edges).toHaveLength(1)
    expect(edges[0]!.kind).toBe('refines')

    const worldLayout = buildWorldRelationGraphLayout({
      claims: [
        {
          claimId: 'wf-1',
          claim: 'Stack policy',
          stage: 'canonical',
          supportingKeepers: ['atlas'],
          supportCount: 1,
          hasSourceBound: true,
          category: 'constraint',
          scope: 'workspace',
          facets: [],
          revision: 3,
        },
        {
          claimId: 'wf-2',
          claim: 'Refined workflow',
          stage: 'consolidated',
          supportingKeepers: ['atlas', 'ocaml-dev'],
          supportCount: 2,
          hasSourceBound: false,
          category: 'validated_approach',
          scope: 'workspace',
          facets: [],
          revision: 4,
        },
      ],
      edges,
      activeConflicts: [],
    })
    expect(worldLayout.nodes).toHaveLength(2)
    expect(worldLayout.edges).toMatchObject([
      { fromId: 'wc:wf-1', toId: 'wc:wf-2', kind: 'refines', reason: 'Narrowed' },
    ])
    const dependencyMap = layoutMemoryDependencies(worldLayout)
    expect(dependencyMap.nodes.find((node) => node.rawId === 'wf-1')!.x)
      .toBeLessThan(dependencyMap.nodes.find((node) => node.rawId === 'wf-2')!.x)

    const claimRows = worldLayout.nodes.map((node) => ({
        claimId: node.rawId, claim: node.fullClaim, category: node.category,
        stage: node.badge, supportingKeepers: [], supportCount: 0, hasSourceBound: false,
        scope: null, facets: [], revision: null,
    }))
    const filtered = buildWorldRelationGraphLayout({
      claims: [...claimRows, { ...claimRows[1]!, claimId: 'wf-3' }, { ...claimRows[1]!, claimId: 'unrelated' }],
      edges: [...edges, { ...edges[0]!, kind: 'refines', fromFactId: 'wf-3', toFactId: 'wf-2' }],
      activeConflicts: [], categoryFilter: 'constraint',
    })
    expect(filtered.nodes.map((node) => node.rawId)).toEqual(['wf-1', 'wf-2', 'wf-3'])
    expect(filtered.edges[1]).toMatchObject({ fromId: 'wc:wf-2', toId: 'wc:wf-3', kind: 'refines' })

    const diff = parseStructuredDiffEntry(
      {
        fact_id: 'wf-2',
        before_text: 'Old policy',
        claim_text: 'New policy',
        author_keeper: 'atlas',
        recorded_at: '2026-12-01T08:00:00Z',
      },
      'updated',
      0,
    )
    expect(diff.beforeText).toBe('Old policy')
    expect(diff.afterText).toBe('New policy')
    expect(diff.authorKeeper).toBe('atlas')
    expect(diff.timestampSec).not.toBeNull()
  })

  it('projects a snapshot without changing ordered relation evidence or borrowing it across snapshots', () => {
    const quotedId = 'c"\\눈'
    const claims = ['a', 'b', quotedId, 'hidden'].map((claimId) => ({
      claimId, claim: `Original ${claimId}`, category: claimId === 'b' ? 'decision' : 'fact',
      stage: 'canonical', supportingKeepers: ['atlas'], supportCount: 1,
      hasSourceBound: true, scope: 'workspace', facets: [], revision: 1,
      provenance: { kind: 'proposed_by' as const, keeperId: 'atlas', sourceFactIds: [`source-${claimId}`] },
    }))
    const edges = decodeWorldMemoryEdges({ edges: [
      { from_fact_id: 'b', to_fact_id: 'a', kind: 'refines', created_seq: 22, reason: 'Later duplicate' },
      { from_fact_id: quotedId, to_fact_id: 'a', kind: 'contradicts', created_seq: 7, reason: 'Recorded contradiction' },
      { from_fact_id: 'b', to_fact_id: 'a', kind: 'refines', created_seq: 3, reason: 'Original reason' },
      { from_fact_id: 'hidden', to_fact_id: 'a', kind: 'refines', created_seq: 4, reason: 'Outside scope' },
    ] })
    const activeConflicts = [
      { conflictId: 'a:' + quotedId, description: 'Suppressed fallback', memberCount: 2, competingClaims: [] },
      { conflictId: 'b:' + quotedId, description: 'Legacy evidence', memberCount: 2, competingClaims: [] },
    ]
    const input = { claims, edges, activeConflicts }
    const snapshot = prepareWorldRelationGraph(input)
    const visible = new Set(['a', 'b', quotedId, 'unknown'])
    const projected = snapshot.project(visible)
    expect(observedLayout(layoutMemoryDependencies(projected))).toEqual(
      observedLayout(layoutMemoryDependencies(buildWorldRelationGraphLayout({ ...input, claimIds: visible }))),
    )
    expect(projected.edges).toMatchObject([
      { fromId: 'wc:a', toId: 'wc:b', reason: 'Original reason' },
      { id: 'we:' + JSON.stringify(['wc:' + quotedId, 'wc:a', 'contradicts']),
        fromId: 'wc:' + quotedId, toId: 'wc:a', reason: 'Recorded contradiction' },
      { id: 'we-cf:' + JSON.stringify(['wc:b', 'wc:' + quotedId]),
        fromId: 'wc:b', toId: 'wc:' + quotedId, reason: 'Legacy evidence' },
    ])
    expect(projected.nodes.every((node) => !('x' in node))).toBe(true)
    expect(projected.edges.every((edge) => !('pathD' in edge))).toBe(true)
    expect(snapshot.project(new Set(claims.map(({ claimId }) => claimId)))).toBe(snapshot.layout)
    const empty = new Set<string>()
    expect(layoutMemoryDependencies(snapshot.project(empty))).toEqual(buildWorldRelationGraphLayout({ ...input, claimIds: empty }))

    const refreshed = prepareWorldRelationGraph({
      ...input, edges: edges.map((edge) => edge.createdSeq === 3 ? { ...edge, reason: 'Refreshed reason' } : edge),
    })
    expect(refreshed.project(visible).edges[0]?.reason).toBe('Refreshed reason')
    expect(snapshot.project(visible).edges[0]?.reason).toBe('Original reason')
  })

  it('preserves placement, relation evidence, and fallback conflicts through a transferred atlas packet', () => {
    const quotedId = 'c"\\눈'
    const claims = ['a', 'b', quotedId, 'isolated', 'other-one', 'other-two'].map((claimId) => ({
      claimId, claim: `Original ${claimId}`.repeat(5), category: claimId === 'b' ? 'decision' : 'fact',
      stage: 'canonical', supportingKeepers: ['atlas'], supportCount: 1,
      hasSourceBound: true, scope: 'workspace', facets: [], revision: 1,
      provenance: { kind: 'proposed_by' as const, keeperId: 'atlas', sourceFactIds: [`source-${claimId}`] },
    }))
    const edges = decodeWorldMemoryEdges({ edges: [
      { from_fact_id: 'b', to_fact_id: 'a', kind: 'supersedes', created_seq: 22, reason: 'Later duplicate' },
      { from_fact_id: quotedId, to_fact_id: 'a', kind: 'contradicts', created_seq: 7, reason: 'Recorded contradiction' },
      { from_fact_id: 'b', to_fact_id: 'a', kind: 'supersedes', created_seq: 3, reason: 'Original reason' },
      { from_fact_id: 'unknown', to_fact_id: 'b', kind: 'refines', created_seq: 4 },
      { from_fact_id: 'other-two', to_fact_id: 'other-one', kind: 'refines', created_seq: 5 },
    ] })
    const activeConflicts = [
      { conflictId: 'a:' + quotedId, description: 'Suppressed fallback', memberCount: 2, competingClaims: [] },
      { conflictId: 'b:' + quotedId, description: 'Legacy evidence', memberCount: 2, competingClaims: [] },
    ]
    const source = { claims, edges, activeConflicts }
    for (const snapshot of [source, { ...source, claims: [] }]) {
      const topology = prepareWorldRelationGraph(snapshot).layout
      for (const compact of [false, true]) {
        const request = packWorldAtlasRequest(snapshot, compact)
        const packet = buildWorldAtlasPacket(structuredClone(request, {
          transfer: [request.relationInputs.buffer, request.sequences.buffer],
        }))
        const received = structuredClone(packet, {
          transfer: [packet.positions.buffer, packet.relations.buffer, packet.memberships.buffer],
        })
        expect(isWorldAtlasPacket(received, snapshot)).toBe(true)
        const restored = unpackWorldAtlasLayout(snapshot, topology, received)
        const baseline = layoutMemoryDependencies(topology, compact)
        expect(observedLayout(restored)).toEqual(observedLayout(baseline))
        expect(unpackWorldAtlasBundles(snapshot, received)).toEqual(indexWorldMemoryBundles(topology))
        if (received.relations.length > 0) {
          expect(isWorldAtlasPacket({ ...received, relations: new Int32Array(1) }, snapshot)).toBe(false)
          const wrongEnd = received.relations.slice()
          wrongEnd[1] = wrongEnd[2]!
          expect(() => unpackWorldAtlasLayout(snapshot, topology, { ...received, relations: wrongEnd })).toThrow()
          const wrongBundle = received.memberships.slice()
          wrongBundle[0] = received.bundles.length
          expect(() => unpackWorldAtlasBundles(snapshot, { ...received, memberships: wrongBundle })).toThrow()
        }
      }
    }
  })

  it('classifies facts created then absorbed or retracted as consumed (never retained) regardless of input order or snapshot absence', () => {
    const lifecycleEvents: readonly KeeperGraphEvent[] = [
      {
        identity: 'ev-create-a',
        recordedAt: 1_794_680_000,
        revision: 10,
        kind: 'created',
        before: [],
        after: [{ memoryId: 'sha256:aaa1', claim: 'Created A' }],
        reason: null,
      },
      {
        identity: 'ev-create-b',
        recordedAt: 1_794_680_100,
        revision: 11,
        kind: 'created',
        before: [],
        after: [{ memoryId: 'sha256:bbb2', claim: 'Created B' }],
        reason: null,
      },
      {
        identity: 'ev-absorb-ab',
        recordedAt: 1_794_680_200,
        revision: 12,
        kind: 'absorbed',
        before: [
          { memoryId: 'sha256:aaa1', claim: 'Created A' },
          { memoryId: 'sha256:bbb2', claim: 'Created B' },
        ],
        after: [{ memoryId: 'sha256:ccc3', claim: 'Merged C' }],
        reason: 'Merged A and B into C',
      },
      {
        identity: 'ev-create-d',
        recordedAt: 1_794_680_300,
        revision: 13,
        kind: 'created',
        before: [],
        after: [{ memoryId: 'sha256:ddd4', claim: 'Created D' }],
        reason: null,
      },
      {
        identity: 'ev-retract-d',
        recordedAt: 1_794_680_400,
        revision: 14,
        kind: 'retracted',
        before: [{ memoryId: 'sha256:ddd4', claim: 'Created D' }],
        after: [],
        reason: 'Operator retracted D',
      },
    ]

    for (const ordered of [lifecycleEvents, [...lifecycleEvents].reverse()]) {
      const layout = buildKeeperMergePipelineLayout({ keeper: 'atlas', events: ordered })
      const byRaw = new Map(layout.nodes.filter((n) => n.kind === 'fact').map((n) => [n.rawId, n]))
      expect(byRaw.get('sha256:aaa1')?.clusterId).toBe('stage:before')
      expect(byRaw.get('sha256:aaa1')?.status).toBe('consumed')
      expect(byRaw.get('sha256:bbb2')?.clusterId).toBe('stage:before')
      expect(byRaw.get('sha256:bbb2')?.status).toBe('consumed')
      expect(byRaw.get('sha256:ddd4')?.clusterId).toBe('stage:before')
      expect(byRaw.get('sha256:ddd4')?.status).toBe('consumed')
      expect(byRaw.get('sha256:ccc3')?.clusterId).toBe('stage:after')
      expect(byRaw.get('sha256:ccc3')?.status).toBe('retained')
      expect(layout.clusters.find((c) => c.id === 'stage:before')?.nodeIds).toHaveLength(3)
      expect(layout.clusters.find((c) => c.id === 'stage:after')?.nodeIds).toHaveLength(1)
    }

    // Cross-checking against current live ordinary facts snapshot prevents facts retracted
    // outside the activity window from appearing as retained outputs.
    const createdOnly: readonly KeeperGraphEvent[] = [
      {
        identity: 'ev-create-e',
        recordedAt: 1_794_680_000,
        revision: 10,
        kind: 'created',
        before: [],
        after: [{ memoryId: 'sha256:eee5', claim: 'Later gone outside window' }],
        reason: null,
      },
      {
        identity: 'ev-create-live',
        recordedAt: 1_794_680_100,
        revision: 11,
        kind: 'created',
        before: [],
        after: [{ memoryId: 'sha256:ccc3', claim: 'Still live' }],
        reason: null,
      },
    ]
    const withSnapshot = buildKeeperMergePipelineLayout({
      keeper: 'atlas',
      events: createdOnly,
      liveFactIds: new Set(['sha256:ccc3']),
    })
    const goneNode = withSnapshot.nodes.find((n) => n.rawId === 'sha256:eee5')
    const liveNode = withSnapshot.nodes.find((n) => n.rawId === 'sha256:ccc3')
    expect(goneNode?.clusterId).toBe('stage:before')
    expect(goneNode?.status).toBe('consumed')
    expect(liveNode?.clusterId).toBe('stage:after')
    expect(liveNode?.status).toBe('retained')
  })

  it('aligns World flow chart brushing with bucketed x-axis timestamps across full and single-point drags', () => {
    const revisions = [
      { recordedAt: '2026-12-01T09:10:00Z' },
      { recordedAt: '2026-12-01T10:20:00Z' },
      { recordedAt: '2026-12-01T11:45:00Z' },
    ]
    const bucketSize = computeWorldFlowBucketSizeSec(revisions)
    expect(bucketSize).toBe(3600)

    const items = revisions.map((r, i) =>
      parseStructuredDiffEntry({ fact_id: `wf-${i + 1}`, claim_text: `Claim ${i + 1}`, recorded_at: r.recordedAt }, 'added', i),
    )

    // Chart plots 1h buckets at 09:00, 10:00, 11:00.
    // Dragging the entire chart [09:00, 11:00] must retain all 3 items (including 11:45 in the last bucket).
    const fullChartRange = {
      fromSec: Math.floor(Date.parse('2026-12-01T09:00:00Z') / 1000),
      toSec: Math.floor(Date.parse('2026-12-01T11:00:00Z') / 1000),
    }
    expect(items.filter((it) => matchesWorldFlowBrushRange(it.timestampSec, fullChartRange, bucketSize))).toHaveLength(3)

    // Dragging tightly around the 10:00 bucket point [09:50, 10:10] must keep the 10:20 item.
    const singlePointRange = {
      fromSec: Math.floor(Date.parse('2026-12-01T09:50:00Z') / 1000),
      toSec: Math.floor(Date.parse('2026-12-01T10:10:00Z') / 1000),
    }
    const matched = items.filter((it) => matchesWorldFlowBrushRange(it.timestampSec, singlePointRange, bucketSize))
    expect(matched.map((it) => it.factId)).toEqual(['wf-2'])

    // Verify 1m (<2h) and 6h (>3d) bucket sizing matches buildMemoryFlowSeries
    expect(computeWorldFlowBucketSizeSec([
      { recordedAt: '2026-12-01T09:00:00Z' },
      { recordedAt: '2026-12-01T09:30:00Z' },
    ])).toBe(60)
    expect(computeWorldFlowBucketSizeSec([
      { recordedAt: '2026-11-26T09:00:00Z' },
      { recordedAt: '2026-12-01T09:00:00Z' },
    ])).toBe(21_600)
  })
})
