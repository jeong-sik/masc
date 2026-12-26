import { placeWorldTerritories } from './memory-dependency-layout'
import {
  prepareWorldAtlasTopology, prepareWorldRelationGraph, worldAtlasClaimTitle, worldAtlasGraphNode, worldAtlasSubtitle,
  type GraphClusterBox, type GraphEdgePath, type GraphNodeBox,
  type MemoryGraphLayout, type MemoryGraphStats, type WorldAtlasGeometrySnapshot, type WorldEdgeKind, type WorldRelationSnapshot,
} from './memory-graph-model'
import { WorldAtlasPlacedRelation } from './memory-atlas-relation-path'
import { indexWorldMemoryBundles, type WorldMemoryBundle, type WorldMemoryBundleIndex } from './world-memory-bundles'

const NODE_ROW_WIDTH = 7
const RELATION_ROW_WIDTH = 3
const RELATION_INPUT_WIDTH = 3
const EDGE_KINDS = ['supersedes', 'refines', 'contradicts'] as const satisfies readonly WorldEdgeKind[]
const EDGE_KIND_ORDER = new Map<WorldEdgeKind, number>(EDGE_KINDS.map((kind, ordinal) => [kind, ordinal]))

export interface WorldAtlasJob {
  readonly claims: WorldAtlasGeometrySnapshot['claims']
  readonly relationInputs: Int32Array<ArrayBuffer>
  readonly sequences: Float64Array<ArrayBuffer>
  readonly activeConflicts: WorldAtlasGeometrySnapshot['activeConflicts']
  readonly compact: boolean
}

export function packWorldAtlasRequest(snapshot: WorldRelationSnapshot, compact: boolean): WorldAtlasJob {
  const claims = snapshot.claims.map(({ claimId, claim, category }) => ({ claimId, title: worldAtlasClaimTitle(claim), category }))
  const claimOrdinals = new Map(claims.map(({ claimId }, ordinal) => [claimId, ordinal]))
  if (claimOrdinals.size !== claims.length || claimOrdinals.has('')) throw new Error('Atlas claim IDs require unique nonempty ordinals')
  const relationInputs = new Int32Array(snapshot.edges.length * RELATION_INPUT_WIDTH)
  const sequences = new Float64Array(snapshot.edges.length)
  snapshot.edges.forEach(({ fromFactId, toFactId, kind, createdSeq }, ordinal) => {
    const offset = ordinal * RELATION_INPUT_WIDTH
    relationInputs[offset] = claimOrdinals.get(fromFactId) ?? -1
    relationInputs[offset + 1] = claimOrdinals.get(toFactId) ?? -1
    relationInputs[offset + 2] = EDGE_KIND_ORDER.get(kind)!
    sequences[ordinal] = createdSeq ?? Number.NaN
  })
  return {
    claims, relationInputs, sequences, compact,
    activeConflicts: snapshot.activeConflicts.map(({ conflictId }) => ({ conflictId })),
  }
}

function readWorldAtlasRequest(job: WorldAtlasJob): WorldAtlasGeometrySnapshot {
  const edges: WorldAtlasGeometrySnapshot['edges'][number][] = []
  const { claims, relationInputs, sequences, activeConflicts } = job
  for (let ordinal = 0; ordinal < sequences.length; ordinal += 1) {
    const offset = ordinal * RELATION_INPUT_WIDTH
    const seq = sequences[ordinal]!
    edges.push({
      fromFactId: claims[relationInputs[offset]!]?.claimId ?? '',
      toFactId: claims[relationInputs[offset + 1]!]?.claimId ?? '',
      kind: EDGE_KINDS[relationInputs[offset + 2]!]!,
      createdSeq: Number.isNaN(seq) ? null : seq,
    })
  }
  return { claims, edges, activeConflicts }
}

export interface WorldAtlasPacket {
  readonly width: number
  readonly height: number
  readonly stats: MemoryGraphStats
  readonly clusters: readonly Omit<GraphClusterBox, 'nodeIds'>[]
  readonly positions: Float64Array<ArrayBuffer>
  readonly relations: Int32Array<ArrayBuffer>
  readonly bundles: readonly WorldMemoryBundle[]
  readonly memberships: Int32Array<ArrayBuffer>
}

export function buildWorldAtlasPacket(job: WorldAtlasJob): WorldAtlasPacket {
  const snapshot = readWorldAtlasRequest(job)
  const topology = prepareWorldAtlasTopology(snapshot)
  const placed = topology.nodes.length > 0 ? placeWorldTerritories(topology, job.compact) : (() => {
    const empty = prepareWorldRelationGraph({ claims: [], edges: [], activeConflicts: [] }).layout
    return { nodes: [], clusters: empty.clusters, width: empty.width, height: empty.height }
  })()
  const claimOrdinals = new Map(snapshot.claims.map(({ claimId }, ordinal) => [claimId, ordinal]))
  const nodeOrdinals = new Map(topology.nodes.map(({ id, rawId }) => [id, claimOrdinals.get(rawId)!]))
  const labels = new Map(topology.nodes.map(({ rawId }, index) => [rawId, index + 1]))
  const clusterOrdinals = new Map(placed.clusters.map(({ id }, ordinal) => [id, ordinal]))
  const positions = new Float64Array(placed.nodes.length * NODE_ROW_WIDTH)
  placed.nodes.forEach(({ rawId, clusterId, x, y, w, h }, ordinal) => {
    const offset = ordinal * NODE_ROW_WIDTH
    positions[offset] = claimOrdinals.get(rawId)!
    positions[offset + 1] = clusterOrdinals.get(clusterId)!
    positions[offset + 2] = x
    positions[offset + 3] = y
    positions[offset + 4] = w
    positions[offset + 5] = h
    positions[offset + 6] = labels.get(rawId)!
  })
  const relations = new Int32Array(topology.edges.length * RELATION_ROW_WIDTH)
  topology.edges.forEach(({ fromId, toId, ordinal: sourceOrdinal }, ordinal) => {
    const offset = ordinal * RELATION_ROW_WIDTH
    relations[offset] = sourceOrdinal
    relations[offset + 1] = nodeOrdinals.get(fromId)!
    relations[offset + 2] = nodeOrdinals.get(toId)!
  })
  const { bundles, bundleByClaim } = indexWorldMemoryBundles(topology)
  const bundleOrdinals = new Map(bundles.map(({ id }, ordinal) => [id, ordinal]))
  const memberships = new Int32Array(snapshot.claims.length)
  memberships.fill(-1)
  for (const [claimId, bundleId] of bundleByClaim) memberships[claimOrdinals.get(claimId)!] = bundleOrdinals.get(bundleId)!
  return {
    width: placed.width, height: placed.height,
    clusters: placed.clusters.map(({ nodeIds: _, ...cluster }) => cluster),
    positions, relations, bundles, memberships,
    stats: {
      clusters: placed.clusters.length, nodes: topology.nodes.length, edges: topology.edges.length,
      conflictsOrInvalidations: topology.conflictsCount, mergesOrRevisions: topology.edges.length - topology.conflictsCount,
    },
  }
}

export function unpackWorldAtlasBundles(snapshot: WorldRelationSnapshot, packet: WorldAtlasPacket): WorldMemoryBundleIndex {
  const bundleByClaim = new Map<string, string>()
  packet.memberships.forEach((ordinal, claim) => {
    if (ordinal !== -1) bundleByClaim.set(snapshot.claims[claim]!.claimId, packet.bundles[ordinal]!.id)
  })
  return { bundles: packet.bundles, bundleByClaim }
}

type AtlasLayoutCaption = Pick<MemoryGraphLayout, 'title' | 'notes'>

export function* hydrateWorldAtlasLayout(
  snapshot: WorldRelationSnapshot, topology: AtlasLayoutCaption, packet: WorldAtlasPacket,
): Generator<undefined, MemoryGraphLayout, undefined> {
  const nodesByClaim = new Array<GraphNodeBox>(snapshot.claims.length)
  const clusters = packet.clusters.map((cluster) => ({ ...cluster, nodeIds: [] as string[] }))
  const nodes: GraphNodeBox[] = []
  const { positions, relations } = packet
  for (let offset = 0; offset < positions.length; offset += NODE_ROW_WIDTH) {
    const ordinal = positions[offset]!
    const claim = snapshot.claims[ordinal]!
    const cluster = clusters[positions[offset + 1]!]!
    const x = positions[offset + 2]!
    const y = positions[offset + 3]!
    const w = positions[offset + 4]!
    const h = positions[offset + 5]!
    const label = positions[offset + 6]!
    const node = { ...worldAtlasGraphNode(claim, label), clusterId: cluster.id, x, y, w, h }
    cluster.nodeIds.push(node.id)
    nodesByClaim[ordinal] = node
    nodes.push(node)
    yield undefined
  }
  const edges: GraphEdgePath[] = []
  for (let offset = 0; offset < relations.length; offset += RELATION_ROW_WIDTH) {
    const ordinal = relations[offset]!
    const from = nodesByClaim[relations[offset + 1]!]!
    const to = nodesByClaim[relations[offset + 2]!]!
    edges.push(new WorldAtlasPlacedRelation({ snapshot, ordinal }, from, to))
    yield undefined
  }
  return {
    mode: 'world', title: topology.title, notes: topology.notes, stats: packet.stats,
    subtitle: worldAtlasSubtitle(nodes.length, edges.length, packet.stats.conflictsOrInvalidations),
    width: packet.width, height: packet.height, clusters, nodes, edges,
  }
}

export function unpackWorldAtlasLayout(snapshot: WorldRelationSnapshot, caption: AtlasLayoutCaption, packet: WorldAtlasPacket): MemoryGraphLayout {
  const hydration = hydrateWorldAtlasLayout(snapshot, caption, packet)
  for (;;) {
    const step = hydration.next()
    if (step.done) return step.value
  }
}
