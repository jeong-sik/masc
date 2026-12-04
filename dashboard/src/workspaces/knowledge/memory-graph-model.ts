/**
 * Pure multi-node Memory Graph, Merge Pipeline, Category Distribution,
 * Mermaid export, and structured Temporal Diff projection engine.
 *
 * Consumes strict wire payloads from:
 * - Keeper Memory OS (`/api/v1/keepers/:k/memory-facts`, `/memory-journal?activity=1`)
 * - World Memory MVCC (`/api/v1/memory/world`, `/api/v1/memory/diff?scope=world`)
 *
 * Edges come strictly from persisted provenance (`basis.derivations`,
 * `revised_from`, `merged_from`, `support_invalidations`, activity
 * `before -> event -> after`, and MVCC `world_edge` / `active_conflicts`).
 * Never infers relationships by claim similarity or timestamp proximity.
 */

import type uPlot from 'uplot'
import type { UPlotBrushRange } from '../../components/primitives/uplot-chart'
import type { MemoryConflictRow, WorldClaimProvenance, WorldClaimRow } from './types'

export type ActivityEventKind =
  | 'created'
  | 'reobserved'
  | 'revised'
  | 'absorbed'
  | 'retracted'
  | 'removed'
  | 'invalidated'
  | 'relation_unavailable'

export function parseActivityEventKind(raw: unknown): ActivityEventKind | null {
  if (typeof raw !== 'string') return null
  switch (raw.trim().toLowerCase()) {
    case 'created':
      return 'created'
    case 'reobserved':
      return 'reobserved'
    case 'revised':
      return 'revised'
    case 'absorbed':
      return 'absorbed'
    case 'retracted':
      return 'retracted'
    case 'removed':
      return 'removed'
    case 'invalidated':
      return 'invalidated'
    case 'relation_unavailable':
      return 'relation_unavailable'
    default:
      return null
  }
}

export type WorldEdgeKind =
  | 'supersedes'
  | 'refines'
  | 'contradicts'
  | 'synthesizes_from'

export function parseWorldEdgeKind(raw: unknown): WorldEdgeKind | null {
  if (typeof raw !== 'string') return null
  switch (raw.trim().toLowerCase()) {
    case 'supersedes':
      return 'supersedes'
    case 'refines':
      return 'refines'
    case 'contradicts':
      return 'contradicts'
    case 'synthesizes_from':
      return 'synthesizes_from'
    default:
      return null
  }
}

export type GraphTone = 'ok' | 'info' | 'warn' | 'err' | 'stalled' | 'brass'

export type GraphNodeStatus =
  | 'retained'
  | 'derived'
  | 'consumed'
  | 'invalidated'
  | 'event'
  | 'canonical'
  | 'consolidated'
  | 'working'

export type GraphEdgeKind =
  | 'derives'
  | 'merges'
  | 'revises'
  | 'invalidated_premise'
  | 'supersedes'
  | 'refines'
  | 'contradicts'
  | 'synthesizes_from'
  | 'activity_in'
  | 'activity_out'
  | 'activity_conflict'
  | 'activity_unconfirmed'

export interface WorldMemoryEdge {
  readonly fromFactId: string
  readonly toFactId: string
  readonly kind: WorldEdgeKind
  readonly reason: string
  readonly createdSeq: number | null
  readonly createdAt: number | null
  readonly actor: string | null
}

export interface FactDerivationLink {
  readonly ruleId: string
  readonly premiseIds: readonly string[]
}

export type KeeperFactBasis =
  | { readonly kind: 'observed' }
  | { readonly kind: 'observed_board'; readonly postId: string; readonly commentId: string | null }
  | { readonly kind: 'derived'; readonly derivations: readonly FactDerivationLink[] }
  | { readonly kind: 'personal'; readonly scopeLabel: string; readonly messageIds: readonly string[] }
  | { readonly kind: 'unknown'; readonly rawKind: string | null }

export interface KeeperGraphFact {
  readonly memoryId: string
  readonly claim: string
  readonly category: string
  readonly origin: string | null
  readonly firstSeen: number
  readonly lastSeen: number
  readonly retrievedCount: number
  readonly basis: KeeperFactBasis
  readonly revisedFrom: readonly string[]
  readonly mergedFrom: readonly string[]
}

export interface KeeperGraphInvalidation {
  readonly memoryId: string
  readonly claim: string
  readonly missingPremiseIds: readonly string[]
}

export interface KeeperActivityFactRef {
  readonly memoryId: string
  readonly claim: string | null
}

export interface KeeperGraphEvent {
  readonly identity: string
  readonly recordedAt: number
  readonly revision: number
  readonly kind: ActivityEventKind
  readonly before: readonly KeeperActivityFactRef[]
  readonly after: readonly KeeperActivityFactRef[]
  readonly reason: string | null
}

export interface CategoryBucket {
  readonly category: string
  readonly observed: number
  readonly derived: number
  readonly total: number
  readonly pendingMolt: boolean
  readonly tone: GraphTone
}

export interface GraphClusterBox {
  readonly id: string
  readonly label: string
  readonly subtitle: string
  readonly tone: GraphTone
  readonly pendingMolt: boolean
  readonly x: number
  readonly y: number
  readonly w: number
  readonly h: number
  readonly nodeIds: readonly string[]
}

export interface GraphNode {
  readonly id: string
  readonly rawId: string
  readonly kind: 'fact' | 'event' | 'claim'
  readonly clusterId: string | null
  readonly category: string
  readonly tag: string
  readonly title: string
  readonly subtitle: string
  readonly fullClaim: string
  readonly status: GraphNodeStatus
  readonly tone: GraphTone
  readonly badge: string
  readonly keepers: readonly string[]
  readonly revision: number | null
  readonly recordedAt: number | null
  readonly retrievedCount: number | null
  readonly basisLabel: string | null
  readonly mergedFrom: readonly string[]
  readonly revisedFrom: readonly string[]
  readonly hasSourceBound: boolean
  readonly evidence?:
    | { readonly kind: 'keeper'; readonly origin: string | null; readonly basis: KeeperFactBasis }
    | { readonly kind: 'world'; readonly provenance: WorldClaimProvenance }
}

export interface GraphNodeBox extends GraphNode {
  readonly x: number
  readonly y: number
  readonly w: number
  readonly h: number
}

export interface GraphBounds {
  readonly left: number
  readonly top: number
  readonly right: number
  readonly bottom: number
}

export interface GraphEdge {
  readonly id: string
  readonly fromId: string
  readonly toId: string
  readonly kind: GraphEdgeKind
  readonly label: string
  readonly reason?: string
  readonly replacementRevision?: { readonly seq: number; readonly factId: string }
  readonly dashed: boolean
  readonly tone: GraphTone
}

export interface GraphEdgePath extends GraphEdge {
  readonly pathD: string
  readonly pathBounds?: GraphBounds
  readonly labelX: number
  readonly labelY: number
}

export interface MemoryGraphStats {
  readonly clusters: number
  readonly nodes: number
  readonly edges: number
  readonly conflictsOrInvalidations: number
  readonly mergesOrRevisions: number
}

export interface MemoryGraphLayout {
  readonly mode: 'categories' | 'merge' | 'world'
  readonly title: string
  readonly subtitle: string
  readonly width: number
  readonly height: number
  readonly clusters: readonly GraphClusterBox[]
  readonly nodes: readonly GraphNodeBox[]
  readonly edges: readonly GraphEdgePath[]
  readonly notes: readonly string[]
  readonly stats: MemoryGraphStats
}

export interface WorldMemoryTopology extends Omit<MemoryGraphLayout, 'mode' | 'edges' | 'nodes'> {
  readonly mode: 'world'
  readonly nodes: readonly GraphNode[]
  readonly edges: readonly GraphEdge[]
}

export interface WorldDiffStructuredEntry {
  readonly key: string
  readonly kind: 'added' | 'updated' | 'retracted'
  readonly factId: string | null
  readonly summary: string
  readonly beforeText: string | null
  readonly afterText: string | null
  readonly authorKeeper: string | null
  readonly recordedAt: string | null
  readonly timestampSec: number | null
  readonly seq: number | null
  readonly rawJson: string
}

const LAYOUT_PAD = 24
const CLUSTER_PAD_X = 16
const CLUSTER_HEAD_H = 44
const CLUSTER_PAD_BOTTOM = 16
const CLUSTER_GAP_X = 52
const CLUSTER_GAP_Y = 32
const CARD_W = 276
const CARD_H = 92
const CARD_GAP_Y = 14
const MERGE_COL_W = 272
const MERGE_EVENT_W = 244
const MERGE_COL_GAP = 68
const MERGE_ROW_GAP = 16

function asRecord(v: unknown): Record<string, unknown> | null {
  return v !== null && typeof v === 'object' && !Array.isArray(v)
    ? (v as Record<string, unknown>)
    : null
}

function asNonEmptyString(v: unknown): string | null {
  if (typeof v !== 'string') return null
  const trimmed = v.trim()
  return trimmed.length > 0 ? trimmed : null
}

function asFiniteNumber(v: unknown): number | null {
  return typeof v === 'number' && Number.isFinite(v) ? v : null
}

export function normalizeCategory(raw: string): string {
  const clean = raw.replace(/[\r\n\t]+/g, ' ').trim()
  return clean.length > 0 ? clean : 'fact'
}

export function shortMemoryId(raw: string): string {
  const clean = raw.trim()
  const idx = clean.indexOf(':')
  const body = idx >= 0 && idx + 1 < clean.length ? clean.slice(idx + 1) : clean
  return body.length <= 10 ? body : body.slice(0, 10)
}

export function toneForCategory(category: string): GraphTone {
  switch (normalizeCategory(category).toLowerCase()) {
    case 'blocker':
      return 'err'
    case 'constraint':
      return 'warn'
    case 'validated_approach':
    case 'goal':
      return 'ok'
    case 'code_change':
    case 'lesson':
      return 'brass'
    default:
      return 'info'
  }
}

export function labelForActivityKind(kind: ActivityEventKind): string {
  switch (kind) {
    case 'created':
      return '+ 생성'
    case 'reobserved':
      return '↻ 재관측'
    case 'revised':
      return '~ 수정 계승'
    case 'absorbed':
      return '⊕ 병합 흡수'
    case 'retracted':
      return '- 철회'
    case 'removed':
      return '✕ 제외'
    case 'invalidated':
      return '! 근거 상실'
    case 'relation_unavailable':
      return '? 관계 미확인'
  }
}

export function toneForActivityKind(kind: ActivityEventKind): GraphTone {
  switch (kind) {
    case 'created':
    case 'reobserved':
      return 'ok'
    case 'revised':
      return 'info'
    case 'absorbed':
      return 'brass'
    case 'retracted':
    case 'removed':
    case 'invalidated':
      return 'err'
    case 'relation_unavailable':
      return 'warn'
  }
}

export function labelForWorldEdgeKind(kind: WorldEdgeKind): string {
  switch (kind) {
    case 'supersedes':
      return '대체'
    case 'refines':
      return '구체화'
    case 'contradicts':
      return '충돌'
    case 'synthesizes_from':
      return '종합'
  }
}

function truncateText(text: string, maxChars: number): string {
  const clean = text.replace(/\s+/g, ' ').trim()
  if (clean.length <= maxChars) return clean
  return `${clean.slice(0, Math.max(1, maxChars - 1))}…`
}

function connectedMemoryIds(
  seeds: ReadonlySet<string>,
  links: Iterable<readonly [string, string]>,
): ReadonlySet<string> {
  const neighbours = new Map<string, string[]>()
  const connect = (from: string, to: string) => {
    const existing = neighbours.get(from)
    if (existing) existing.push(to)
    else neighbours.set(from, [to])
  }
  for (const [from, to] of links) {
    connect(from, to)
    connect(to, from)
  }
  const visible = new Set(seeds)
  for (const id of visible) {
    for (const neighbour of neighbours.get(id) ?? []) visible.add(neighbour)
  }
  return visible
}

export function boardMemorySourceHref(basis: Extract<KeeperFactBasis, { kind: 'observed_board' }>): string {
  const post = `#/knowledge/board/${encodeURIComponent(basis.postId)}`
  return basis.commentId ? `${post}?comment=${encodeURIComponent(basis.commentId)}` : post
}

export function formatBasisLabel(basis: KeeperFactBasis): string {
  switch (basis.kind) {
    case 'observed':
      return '관측'
    case 'observed_board':
      return basis.commentId ? `보드 ${basis.postId}#${basis.commentId}` : `보드 ${basis.postId}`
    case 'derived':
      return `유도 (${basis.derivations.length})`
    case 'personal':
      return basis.scopeLabel ? `개인 · ${basis.scopeLabel}` : '개인'
    case 'unknown':
      return basis.rawKind ? `미확인 (${basis.rawKind})` : '미확인'
  }
}

export function makeEdgePath(from: GraphNodeBox, to: GraphNodeBox, horizontal = false): {
  readonly pathD: string
  readonly pathBounds: GraphBounds
  readonly labelX: number
  readonly labelY: number
} {
  const fromCx = from.x + from.w / 2
  const fromCy = from.y + from.h / 2
  const toCx = to.x + to.w / 2
  const toCy = to.y + to.h / 2
  const dx = toCx - fromCx
  const dy = toCy - fromCy

  let x1: number
  let y1: number
  let x2: number
  let y2: number
  let c1x: number
  let c1y: number
  let c2x: number
  let c2y: number

  if ((horizontal && dx !== 0) || Math.abs(dx) >= Math.abs(dy) * 0.65) {
    const right = dx >= 0
    x1 = right ? from.x + from.w : from.x
    y1 = fromCy
    x2 = right ? to.x : to.x + to.w
    y2 = toCy
    const span = Math.max(36, Math.abs(x2 - x1) * 0.45)
    c1x = right ? x1 + span : x1 - span
    c1y = y1
    c2x = right ? x2 - span : x2 + span
    c2y = y2
  } else {
    const down = dy >= 0
    x1 = fromCx
    y1 = down ? from.y + from.h : from.y
    x2 = toCx
    y2 = down ? to.y : to.y + to.h
    const span = Math.max(32, Math.abs(y2 - y1) * 0.45)
    c1x = x1
    c1y = down ? y1 + span : y1 - span
    c2x = x2
    c2y = down ? y2 - span : y2 + span
  }

  const labelX = 0.125 * x1 + 0.375 * c1x + 0.375 * c2x + 0.125 * x2
  const labelY = 0.125 * y1 + 0.375 * c1y + 0.375 * c2y + 0.125 * y2
  const pathD = `M ${Math.round(x1)} ${Math.round(y1)} C ${Math.round(c1x)} ${Math.round(c1y)}, ${Math.round(c2x)} ${Math.round(c2y)}, ${Math.round(x2)} ${Math.round(y2)}`
  // A Bézier curve lies inside the hull of its endpoints and control points.
  const pathBounds = {
    left: Math.round(Math.min(x1, c1x, c2x, x2)),
    top: Math.round(Math.min(y1, c1y, c2y, y2)),
    right: Math.round(Math.max(x1, c1x, c2x, x2)),
    bottom: Math.round(Math.max(y1, c1y, c2y, y2)),
  }
  return { pathD, pathBounds, labelX: Math.round(labelX), labelY: Math.round(labelY) }
}

/**
 * Decode additive `edges[]` emitted by `GET /api/v1/memory/world` (MVCC DB).
 * Returns an empty array on legacy ledgers or when no valid edges exist.
 */
export function decodeWorldMemoryEdges(rawPayload: unknown): readonly WorldMemoryEdge[] {
  const root = asRecord(rawPayload)
  if (!root) return []
  const data = asRecord(root.data) ?? root
  const rawEdges = data.edges
  if (!Array.isArray(rawEdges)) return []
  const out: WorldMemoryEdge[] = []
  for (const item of rawEdges) {
    const rec = asRecord(item)
    if (!rec) continue
    const fromFactId = asNonEmptyString(rec.from_fact_id)
    const toFactId = asNonEmptyString(rec.to_fact_id)
    const kind = parseWorldEdgeKind(rec.kind)
    if (!fromFactId || !toFactId || !kind || fromFactId === toFactId) continue
    out.push({
      fromFactId,
      toFactId,
      kind,
      reason: asNonEmptyString(rec.reason) ?? '',
      createdSeq: asFiniteNumber(rec.created_seq),
      createdAt: asFiniteNumber(rec.created_at),
      actor: asNonEmptyString(rec.actor),
    })
  }
  return out
}

export function buildCategoryDistribution(
  facts: readonly KeeperGraphFact[],
  pendingMoltCategories: readonly string[] = [],
): readonly CategoryBucket[] {
  const pending = new Set(pendingMoltCategories.map(normalizeCategory))
  const byCat = new Map<string, { observed: number; derived: number }>()
  for (const fact of facts) {
    const cat = normalizeCategory(fact.category)
    const cur = byCat.get(cat) ?? { observed: 0, derived: 0 }
    if (fact.basis.kind === 'derived') cur.derived += 1
    else cur.observed += 1
    byCat.set(cat, cur)
  }
  return [...byCat.entries()]
    .map(([category, counts]) => {
      const pendingMolt = pending.has(category)
      return {
        category,
        observed: counts.observed,
        derived: counts.derived,
        total: counts.observed + counts.derived,
        pendingMolt,
        tone: pendingMolt ? 'warn' : toneForCategory(category),
      } satisfies CategoryBucket
    })
    .sort((a, b) => (b.total - a.total) || a.category.localeCompare(b.category))
}

export function buildKeeperMergeVelocityData(events: readonly KeeperGraphEvent[]): uPlot.AlignedData {
  if (events.length === 0) return [[], [], [], []]
  const byRev = new Map<number, { ts: number; created: number; merged: number; removed: number }>()
  for (const ev of events) {
    const ts = ev.recordedAt > 0 ? ev.recordedAt : 0
    if (ts <= 0) continue
    const cur = byRev.get(ev.revision) ?? { ts, created: 0, merged: 0, removed: 0 }
    cur.ts = Math.max(cur.ts, ts)
    switch (ev.kind) {
      case 'created':
      case 'reobserved':
        cur.created += 1
        break
      case 'absorbed':
      case 'revised':
        cur.merged += 1
        break
      case 'retracted':
      case 'removed':
      case 'invalidated':
        cur.removed += 1
        break
      case 'relation_unavailable':
        break
    }
    byRev.set(ev.revision, cur)
  }
  const rows = [...byRev.entries()].sort((a, b) => a[1].ts - b[1].ts || a[0] - b[0])
  if (rows.length === 0) return [[], [], [], []]
  const timestamps: number[] = []
  const created: number[] = []
  const merged: number[] = []
  const removed: number[] = []
  for (const [, row] of rows) {
    // Guarantee strictly increasing x timestamps for uPlot
    const prevTs = timestamps.length > 0 ? timestamps[timestamps.length - 1]! : -Infinity
    timestamps.push(row.ts <= prevTs ? prevTs + 1 : row.ts)
    created.push(row.created)
    merged.push(row.merged)
    removed.push(row.removed)
  }
  return [timestamps, created, merged, removed]
}

export function buildKeeperCategoryGraphLayout(input: {
  readonly keeper: string
  readonly revision: number
  readonly facts: readonly KeeperGraphFact[]
  readonly pendingMoltCategories?: readonly string[]
  readonly invalidations?: readonly KeeperGraphInvalidation[]
  readonly categoryFilter?: string | null
  readonly searchQuery?: string
}): MemoryGraphLayout {
  const pendingSet = new Set((input.pendingMoltCategories ?? []).map(normalizeCategory))
  const q = (input.searchQuery ?? '').trim().toLowerCase()
  const catFilter = input.categoryFilter ? normalizeCategory(input.categoryFilter) : null

  const filteredFacts = input.facts.filter((f) => {
    if (catFilter && normalizeCategory(f.category) !== catFilter) return false
    if (!q) return true
    return f.claim.toLowerCase().includes(q)
      || f.category.toLowerCase().includes(q)
      || f.memoryId.toLowerCase().includes(q)
  })

  const grouped = new Map<string, KeeperGraphFact[]>()
  for (const f of filteredFacts) {
    const cat = normalizeCategory(f.category)
    const list = grouped.get(cat) ?? []
    list.push(f)
    grouped.set(cat, list)
  }

  const sortedGroups = [...grouped.entries()].sort((a, b) => a[0].localeCompare(b[0]))

  interface PendingEdge {
    readonly fromRawId: string
    readonly toRawId: string
    readonly kind: GraphEdgeKind
    readonly label: string
    readonly reason?: string
    readonly dashed: boolean
    readonly tone: GraphTone
  }

  const rawEdges: PendingEdge[] = []
  const seenEdge = new Set<string>()
  const addEdge = (edge: PendingEdge) => {
    if (!edge.fromRawId || !edge.toRawId || edge.fromRawId === edge.toRawId) return
    const key = JSON.stringify([edge.fromRawId, edge.toRawId, edge.kind, edge.reason])
    if (seenEdge.has(key)) return
    seenEdge.add(key)
    rawEdges.push(edge)
  }

  const allLiveFactById = new Map<string, KeeperGraphFact>(input.facts.map((f) => [f.memoryId, f]))
  const knownFactIds = new Set<string>(filteredFacts.map((f) => f.memoryId))
  for (const f of input.facts) {
    if (f.basis.kind === 'derived') {
      for (const d of f.basis.derivations) {
        for (const pid of d.premiseIds) {
          addEdge({
            fromRawId: pid,
            toRawId: f.memoryId,
            kind: 'derives',
            label: '유도',
            reason: d.ruleId || undefined,
            dashed: false,
            tone: 'info',
          })
        }
      }
    }
    for (const prev of f.mergedFrom) {
      addEdge({
        fromRawId: prev,
        toRawId: f.memoryId,
        kind: 'merges',
        label: '병합 흡수',
        dashed: false,
        tone: 'brass',
      })
    }
    for (const prev of f.revisedFrom) {
      addEdge({
        fromRawId: prev,
        toRawId: f.memoryId,
        kind: 'revises',
        label: '수정 계승',
        dashed: false,
        tone: 'ok',
      })
    }
  }

  const allInvalidations = input.invalidations ?? []
  const matchingInvalidations = allInvalidations.filter((inv) => {
    if (catFilter && catFilter !== 'invalidated') {
      return knownFactIds.has(inv.memoryId)
    }
    if (!q) return true
    return inv.claim.toLowerCase().includes(q)
      || inv.memoryId.toLowerCase().includes(q)
      || inv.missingPremiseIds.some((pid) => pid.toLowerCase().includes(q))
  })
  for (const inv of allInvalidations) {
    for (const pid of inv.missingPremiseIds) {
      addEdge({
        fromRawId: pid,
        toRawId: inv.memoryId,
        kind: 'invalidated_premise',
        label: '근거 상실',
        dashed: true,
        tone: 'err',
      })
    }
  }

  const visibleIds = catFilter || q ? connectedMemoryIds(
    new Set([...knownFactIds, ...matchingInvalidations.map((inv) => inv.memoryId)]),
    rawEdges.map(({ fromRawId, toRawId }) => [fromRawId, toRawId] as const),
  ) : null
  const invalidations = visibleIds ? allInvalidations.filter((inv) => visibleIds.has(inv.memoryId)) : allInvalidations
  const standaloneInvalidations = new Map<string, KeeperGraphInvalidation>()
  for (const inv of invalidations) {
    if (!allLiveFactById.has(inv.memoryId) && !standaloneInvalidations.has(inv.memoryId)) {
      standaloneInvalidations.set(inv.memoryId, inv)
    }
  }
  const visibleEdges = visibleIds ? rawEdges.filter((edge) => visibleIds.has(edge.fromRawId)) : rawEdges
  const externalLiveFacts: KeeperGraphFact[] = []
  const externalLiveSeen = new Set<string>()
  const priorIds: string[] = []
  const priorSeen = new Set<string>()
  for (const e of visibleEdges) {
    for (const rawId of [e.fromRawId, e.toRawId]) {
      if (knownFactIds.has(rawId) || standaloneInvalidations.has(rawId)) continue
      const liveFact = allLiveFactById.get(rawId)
      if (liveFact) {
        if (!externalLiveSeen.has(rawId)) {
          externalLiveSeen.add(rawId)
          externalLiveFacts.push(liveFact)
        }
      } else if (!priorSeen.has(rawId)) {
        priorSeen.add(rawId)
        priorIds.push(rawId)
      }
    }
  }

  // Build cluster column specifications
  interface ClusterDraft {
    readonly id: string
    readonly label: string
    readonly subtitle: string
    readonly tone: GraphTone
    readonly pendingMolt: boolean
    readonly items: readonly Omit<GraphNodeBox, 'x' | 'y' | 'w' | 'h'>[]
  }

  const makeLiveFactCard = (
    f: KeeperGraphFact,
    clusterId: string,
    tagPrefix: 'F' | 'R',
    catLabel: string,
  ): Omit<GraphNodeBox, 'x' | 'y' | 'w' | 'h'> => {
    const tag = `${tagPrefix}${seq++}`
    const isDerived = f.basis.kind === 'derived'
    const isUnknownBasis = f.basis.kind === 'unknown'
    const mergeBadge = f.mergedFrom.length > 0 ? ` · ⊕${f.mergedFrom.length}` : ''
    const revBadge = f.revisedFrom.length > 0 ? ` · ~${f.revisedFrom.length}` : ''
    const originText = truncateText(f.origin ?? '미상', 18)
    return {
      id: `node:${f.memoryId}`,
      rawId: f.memoryId,
      kind: 'fact',
      clusterId,
      category: catLabel,
      tag,
      title: truncateText(f.claim, 68),
      subtitle: `${shortMemoryId(f.memoryId)} · ${originText}`,
      fullClaim: f.claim,
      status: isDerived ? 'derived' : 'retained',
      tone: isUnknownBasis ? 'warn' : isDerived ? 'info' : 'ok',
      badge: `${formatBasisLabel(f.basis)}${mergeBadge}${revBadge}`,
      keepers: [input.keeper],
      revision: input.revision,
      recordedAt: f.lastSeen > 0 ? f.lastSeen : null,
      retrievedCount: f.retrievedCount,
      basisLabel: formatBasisLabel(f.basis),
      mergedFrom: f.mergedFrom,
      revisedFrom: f.revisedFrom,
      hasSourceBound: false,
      evidence: { kind: 'keeper', origin: f.origin, basis: f.basis },
    }
  }

  const drafts: ClusterDraft[] = []
  let seq = 1
  for (const [cat, items] of sortedGroups) {
    const cid = `cat:${cat}`
    const derivedCount = items.filter((f) => f.basis.kind === 'derived').length
    const pendingMolt = pendingSet.has(cat)
    drafts.push({
      id: cid,
      label: cat,
      subtitle: `${items.length}건 · 유도 ${derivedCount}${pendingMolt ? ' · 정리 대기' : ''}`,
      tone: pendingMolt ? 'warn' : toneForCategory(cat),
      pendingMolt,
      items: items.map((f) => makeLiveFactCard(f, cid, 'F', cat)),
    })
  }

  if (externalLiveFacts.length > 0) {
    const cid = 'cat:__external_live'
    drafts.push({
      id: cid,
      label: '타 카테고리 참조 기억 (활성)',
      subtitle: `${externalLiveFacts.length}건`,
      tone: 'info',
      pendingMolt: false,
      items: externalLiveFacts.map((f) => makeLiveFactCard(f, cid, 'R', normalizeCategory(f.category))),
    })
  }

  if (priorIds.length > 0) {
    const cid = 'cat:__prior'
    drafts.push({
      id: cid,
      label: '이전 · 흡수된 선행 기억',
      subtitle: `${priorIds.length}건`,
      tone: 'brass',
      pendingMolt: false,
      items: priorIds.map((rawId) => ({
        id: `node:${rawId}`,
        rawId,
        kind: 'fact',
        clusterId: cid,
        category: 'prior',
        tag: `P${seq++}`,
        title: `선행 기억 (${shortMemoryId(rawId)})`,
        subtitle: `${shortMemoryId(rawId)} · 병합/수정으로 계승됨`,
        fullClaim: `현재 스냅샷에서 병합·수정·유도의 선행 근거로 참조되는 기억 (${rawId})`,
        status: 'consumed',
        tone: 'brass',
        badge: '이전 기억',
        keepers: [input.keeper],
        revision: null,
        recordedAt: null,
        retrievedCount: null,
        basisLabel: null,
        mergedFrom: [],
        revisedFrom: [],
        hasSourceBound: false,
      })),
    })
  }

  if (standaloneInvalidations.size > 0) {
    const cid = 'cat:__invalidated'
    drafts.push({
      id: cid,
      label: '근거 상실 (Support Invalidated)',
      subtitle: `${standaloneInvalidations.size}건`,
      tone: 'err',
      pendingMolt: false,
      items: Array.from(standaloneInvalidations.values(), (inv) => ({
        id: `node:${inv.memoryId}`,
        rawId: inv.memoryId,
        kind: 'fact',
        clusterId: cid,
        category: 'invalidated',
        tag: `I${seq++}`,
        title: truncateText(inv.claim, 68),
        subtitle: `${shortMemoryId(inv.memoryId)} · 누락 전제 ${inv.missingPremiseIds.length}건`,
        fullClaim: inv.claim,
        status: 'invalidated',
        tone: 'err',
        badge: '근거 상실',
        keepers: [input.keeper],
        revision: input.revision,
        recordedAt: null,
        retrievedCount: null,
        basisLabel: '누락 전제',
        mergedFrom: [],
        revisedFrom: [],
        hasSourceBound: false,
      })),
    })
  }

  const colCount = drafts.length >= 3 ? 3 : Math.max(1, drafts.length)
  const clusterW = CARD_W + CLUSTER_PAD_X * 2
  const colHeights = new Array<number>(colCount).fill(LAYOUT_PAD)
  const clusters: GraphClusterBox[] = []
  const nodes: GraphNodeBox[] = []
  const nodeByRawId = new Map<string, GraphNodeBox>()

  for (const draft of drafts) {
    if (draft.items.length === 0) continue
    // Greedy shortest-column placement keeps graph aspect ratio compact
    let bestCol = 0
    for (let c = 1; c < colCount; c += 1) {
      if (colHeights[c]! < colHeights[bestCol]!) bestCol = c
    }
    const cx = LAYOUT_PAD + bestCol * (clusterW + CLUSTER_GAP_X)
    const cy = colHeights[bestCol]!
    const ch = CLUSTER_HEAD_H + draft.items.length * CARD_H + Math.max(0, draft.items.length - 1) * CARD_GAP_Y + CLUSTER_PAD_BOTTOM

    const nodeIds: string[] = []
    draft.items.forEach((item, idx) => {
      const nx = cx + CLUSTER_PAD_X
      const ny = cy + CLUSTER_HEAD_H + idx * (CARD_H + CARD_GAP_Y)
      const placed: GraphNodeBox = { ...item, x: nx, y: ny, w: CARD_W, h: CARD_H }
      nodes.push(placed)
      nodeIds.push(placed.id)
      nodeByRawId.set(placed.rawId, placed)
    })

    clusters.push({
      id: draft.id,
      label: draft.label,
      subtitle: draft.subtitle,
      tone: draft.tone,
      pendingMolt: draft.pendingMolt,
      x: cx,
      y: cy,
      w: clusterW,
      h: ch,
      nodeIds,
    })
    colHeights[bestCol] = cy + ch + CLUSTER_GAP_Y
  }

  const edges: GraphEdgePath[] = []
  let mergeOrRevCount = 0
  visibleEdges.forEach((e, idx) => {
    const from = nodeByRawId.get(e.fromRawId)
    const to = nodeByRawId.get(e.toRawId)
    if (!from || !to) return
    if (e.kind === 'merges' || e.kind === 'revises') mergeOrRevCount += 1
    const geom = makeEdgePath(from, to)
    edges.push({
      id: `edge:${idx}:${e.kind}`,
      fromId: from.id,
      toId: to.id,
      kind: e.kind,
      label: e.label,
      reason: e.reason,
      dashed: e.dashed,
      tone: e.tone,
      ...geom,
    })
  })

  const width = Math.max(640, LAYOUT_PAD * 2 + colCount * clusterW + Math.max(0, colCount - 1) * CLUSTER_GAP_X)
  const height = Math.max(320, Math.max(...colHeights, LAYOUT_PAD) + LAYOUT_PAD)

  return {
    mode: 'categories',
    title: `기억 카테고리 · 유도 그래프 · ${input.keeper}`,
    subtitle: `r${input.revision} · 카테고리 ${sortedGroups.length}개 · 사실 ${filteredFacts.length}건 · 연결 ${edges.length}건`,
    width,
    height,
    clusters,
    nodes,
    edges,
    notes: invalidations.length > 0 ? [`근거 상실로 무효화된 유도 기억 ${invalidations.length}건이 감지되었습니다.`] : [],
    stats: {
      clusters: sortedGroups.length,
      nodes: nodes.length,
      edges: edges.length,
      conflictsOrInvalidations: invalidations.length,
      mergesOrRevisions: mergeOrRevCount,
    },
  }
}

const CONSUMING_ACTIVITY_KINDS: ReadonlySet<ActivityEventKind> = new Set([
  'absorbed',
  'revised',
  'retracted',
  'removed',
  'invalidated',
  'relation_unavailable',
])

function badgeForConsumedFact(
  consumedKind: ActivityEventKind | undefined,
  absentFromLive: boolean,
): string {
  switch (consumedKind) {
    case 'absorbed':
      return '흡수됨'
    case 'revised':
      return '수정 이전'
    case 'retracted':
      return '철회됨'
    case 'removed':
      return '제거됨'
    case 'invalidated':
      return '무효화됨'
    case 'relation_unavailable':
      return '관계 미확인'
    case 'created':
    case 'reobserved':
    case undefined:
      return absentFromLive ? '현재 미보유' : '이전 / 흡수'
  }
}

export function buildKeeperMergePipelineLayout(input: {
  readonly keeper: string
  readonly events: readonly KeeperGraphEvent[]
  readonly factCategories?: ReadonlyMap<string, string>
  readonly liveFactIds?: ReadonlySet<string>
  readonly brushRange?: UPlotBrushRange | null
  readonly notes?: readonly string[]
}): MemoryGraphLayout {
  const filteredEvents = input.brushRange
    ? input.events.filter((ev) => ev.recordedAt >= input.brushRange!.fromSec && ev.recordedAt <= input.brushRange!.toSec)
    : input.events

  // Evaluate final lifecycle chronologically so a fact created earlier in the
  // window and subsequently absorbed/revised/retracted/removed/invalidated is
  // classified as consumed (left column), never as a retained output (right column).
  const chronologicalEvents = filteredEvents
    .map((ev, idx) => ({ ev, idx }))
    .sort((a, b) => (a.ev.revision - b.ev.revision) || (a.ev.recordedAt - b.ev.recordedAt) || (a.idx - b.idx))

  const finalLifecycle = new Map<string, 'produced' | 'consumed'>()
  const consumedByKind = new Map<string, ActivityEventKind>()
  const factClaims = new Map<string, string>()

  for (const { ev } of chronologicalEvents) {
    const afterInEv = new Set<string>()
    for (const f of ev.after) {
      afterInEv.add(f.memoryId)
      finalLifecycle.set(f.memoryId, 'produced')
      consumedByKind.delete(f.memoryId)
      if (f.claim && f.claim.trim()) factClaims.set(f.memoryId, f.claim.trim())
    }
    for (const f of ev.before) {
      if (f.claim && f.claim.trim()) factClaims.set(f.memoryId, f.claim.trim())
      if (CONSUMING_ACTIVITY_KINDS.has(ev.kind) && !afterInEv.has(f.memoryId)) {
        finalLifecycle.set(f.memoryId, 'consumed')
        consumedByKind.set(f.memoryId, ev.kind)
      } else if (!finalLifecycle.has(f.memoryId)) {
        finalLifecycle.set(f.memoryId, 'consumed')
      }
    }
  }

  const isRetainedOutput = (memoryId: string): boolean => {
    if (finalLifecycle.get(memoryId) !== 'produced') return false
    if (input.liveFactIds && !input.liveFactIds.has(memoryId)) return false
    return true
  }

  const leftFactIds: string[] = []
  const rightFactIds: string[] = []
  const seenFact = new Set<string>()
  for (const ev of filteredEvents) {
    for (const f of ev.before) {
      if (seenFact.has(f.memoryId)) continue
      seenFact.add(f.memoryId)
      if (isRetainedOutput(f.memoryId)) rightFactIds.push(f.memoryId)
      else leftFactIds.push(f.memoryId)
    }
    for (const f of ev.after) {
      if (seenFact.has(f.memoryId)) continue
      seenFact.add(f.memoryId)
      if (isRetainedOutput(f.memoryId)) rightFactIds.push(f.memoryId)
      else leftFactIds.push(f.memoryId)
    }
  }

  const colLeftX = LAYOUT_PAD + CLUSTER_PAD_X
  const colCenterX = colLeftX + MERGE_COL_W + MERGE_COL_GAP
  const colRightX = colCenterX + MERGE_EVENT_W + MERGE_COL_GAP

  const clusters: GraphClusterBox[] = []
  const nodes: GraphNodeBox[] = []
  const nodeById = new Map<string, GraphNodeBox>()

  const buildFactCard = (rawId: string, idx: number, x: number, y: number, isOutput: boolean, clusterId: string): GraphNodeBox => {
    const claim = factClaims.get(rawId) ?? '(본문 보고 안 됨)'
    const cat = input.factCategories?.get(rawId) ?? 'memory'
    const tag = isOutput ? `O${idx + 1}` : `P${idx + 1}`
    const absentFromLive = Boolean(input.liveFactIds && !input.liveFactIds.has(rawId))
    return {
      id: `mf:${rawId}`,
      rawId,
      kind: 'fact',
      clusterId,
      category: cat,
      tag,
      title: truncateText(claim, 64),
      subtitle: `${shortMemoryId(rawId)} · ${cat}`,
      fullClaim: claim,
      status: isOutput ? 'retained' : 'consumed',
      tone: isOutput ? 'ok' : 'brass',
      badge: isOutput ? '반영 결과' : badgeForConsumedFact(consumedByKind.get(rawId), absentFromLive),
      keepers: [input.keeper],
      revision: null,
      recordedAt: null,
      retrievedCount: null,
      basisLabel: null,
      mergedFrom: [],
      revisedFrom: [],
      hasSourceBound: false,
      x,
      y,
      w: MERGE_COL_W,
      h: CARD_H,
    }
  }

  const leftNodes: GraphNodeBox[] = leftFactIds.map((rawId, i) => {
    const n = buildFactCard(rawId, i, colLeftX, LAYOUT_PAD + CLUSTER_HEAD_H + i * (CARD_H + MERGE_ROW_GAP), false, 'stage:before')
    nodes.push(n)
    nodeById.set(n.id, n)
    return n
  })

  if (leftNodes.length > 0) {
    clusters.push({
      id: 'stage:before',
      label: '선행 · 흡수 / 철회 기억',
      subtitle: `${leftNodes.length}건`,
      tone: 'brass',
      pendingMolt: false,
      x: LAYOUT_PAD,
      y: LAYOUT_PAD,
      w: MERGE_COL_W + CLUSTER_PAD_X * 2,
      h: CLUSTER_HEAD_H + leftNodes.length * CARD_H + Math.max(0, leftNodes.length - 1) * MERGE_ROW_GAP + CLUSTER_PAD_BOTTOM,
      nodeIds: leftNodes.map((n) => n.id),
    })
  }

  const eventNodes: GraphNodeBox[] = filteredEvents.map((ev, i) => {
    const tone = toneForActivityKind(ev.kind)
    const n: GraphNodeBox = {
      id: `me:${i}:${ev.identity}`,
      rawId: ev.identity,
      kind: 'event',
      clusterId: 'stage:events',
      category: ev.kind,
      tag: `r${ev.revision}`,
      title: labelForActivityKind(ev.kind),
      subtitle: `${ev.before.length} → ${ev.kind === 'relation_unavailable' ? '?' : ev.after.length}${ev.reason ? ` · ${truncateText(ev.reason, 36)}` : ''}`,
      fullClaim: ev.reason ?? `${labelForActivityKind(ev.kind)} (revision ${ev.revision})`,
      status: 'event',
      tone,
      badge: `r${ev.revision}`,
      keepers: [input.keeper],
      revision: ev.revision,
      recordedAt: ev.recordedAt > 0 ? ev.recordedAt : null,
      retrievedCount: null,
      basisLabel: null,
      mergedFrom: ev.before.map((b) => b.memoryId),
      revisedFrom: [],
      hasSourceBound: false,
      x: colCenterX,
      y: LAYOUT_PAD + CLUSTER_HEAD_H + i * (CARD_H + MERGE_ROW_GAP),
      w: MERGE_EVENT_W,
      h: CARD_H,
    }
    nodes.push(n)
    nodeById.set(n.id, n)
    return n
  })

  if (eventNodes.length > 0) {
    clusters.push({
      id: 'stage:events',
      label: 'Librarian 병합 · 변천 이벤트',
      subtitle: `${eventNodes.length}건`,
      tone: 'info',
      pendingMolt: false,
      x: colCenterX - CLUSTER_PAD_X,
      y: LAYOUT_PAD,
      w: MERGE_EVENT_W + CLUSTER_PAD_X * 2,
      h: CLUSTER_HEAD_H + eventNodes.length * CARD_H + Math.max(0, eventNodes.length - 1) * MERGE_ROW_GAP + CLUSTER_PAD_BOTTOM,
      nodeIds: eventNodes.map((n) => n.id),
    })
  }

  const rightNodes: GraphNodeBox[] = rightFactIds.map((rawId, i) => {
    const n = buildFactCard(rawId, i, colRightX, LAYOUT_PAD + CLUSTER_HEAD_H + i * (CARD_H + MERGE_ROW_GAP), true, 'stage:after')
    nodes.push(n)
    nodeById.set(n.id, n)
    return n
  })

  if (rightNodes.length > 0) {
    clusters.push({
      id: 'stage:after',
      label: '생성 · 정본화 기억',
      subtitle: `${rightNodes.length}건`,
      tone: 'ok',
      pendingMolt: false,
      x: colRightX - CLUSTER_PAD_X,
      y: LAYOUT_PAD,
      w: MERGE_COL_W + CLUSTER_PAD_X * 2,
      h: CLUSTER_HEAD_H + rightNodes.length * CARD_H + Math.max(0, rightNodes.length - 1) * MERGE_ROW_GAP + CLUSTER_PAD_BOTTOM,
      nodeIds: rightNodes.map((n) => n.id),
    })
  }

  const edges: GraphEdgePath[] = []
  let mergesOrRevisions = 0
  let conflictsOrInvalidations = 0

  filteredEvents.forEach((ev, i) => {
    const evNode = eventNodes[i]!
    const unconfirmed = ev.kind === 'relation_unavailable'
    const bad = ev.kind === 'retracted' || ev.kind === 'removed' || ev.kind === 'invalidated'
    if (ev.kind === 'absorbed' || ev.kind === 'revised') mergesOrRevisions += 1
    if (bad) conflictsOrInvalidations += 1

    ev.before.forEach((b, bi) => {
      const src = nodeById.get(`mf:${b.memoryId}`)
      if (!src) return
      const geom = makeEdgePath(src, evNode)
      edges.push({
        id: `me-in:${i}:${bi}`,
        fromId: src.id,
        toId: evNode.id,
        kind: unconfirmed ? 'activity_unconfirmed' : bad ? 'activity_conflict' : 'activity_in',
        label: '',
        dashed: unconfirmed,
        tone: unconfirmed ? 'warn' : bad ? 'err' : 'brass',
        ...geom,
      })
    })
    ev.after.forEach((a, ai) => {
      const dst = nodeById.get(`mf:${a.memoryId}`)
      if (!dst) return
      const geom = makeEdgePath(evNode, dst)
      edges.push({
        id: `me-out:${i}:${ai}`,
        fromId: evNode.id,
        toId: dst.id,
        kind: unconfirmed ? 'activity_unconfirmed' : 'activity_out',
        label: ev.kind === 'absorbed' ? '병합' : ev.kind === 'revised' ? '수정' : '',
        dashed: unconfirmed,
        tone: unconfirmed ? 'warn' : ev.kind === 'absorbed' ? 'brass' : 'ok',
        ...geom,
      })
    })
  })

  const maxH = clusters.reduce((acc, c) => Math.max(acc, c.y + c.h), 260)
  const width = colRightX + MERGE_COL_W + CLUSTER_PAD_X + LAYOUT_PAD
  const height = maxH + LAYOUT_PAD

  return {
    mode: 'merge',
    title: `기억 병합 · 변천 파이프라인 · ${input.keeper}`,
    subtitle: `이벤트 ${filteredEvents.length}건 · 관련 기억 ${leftNodes.length + rightNodes.length}건 · 연결 ${edges.length}건`,
    width,
    height,
    clusters,
    nodes,
    edges,
    notes: input.notes ?? [],
    stats: {
      clusters: clusters.length,
      nodes: nodes.length,
      edges: edges.length,
      conflictsOrInvalidations,
      mergesOrRevisions,
    },
  }
}

export interface WorldSynthesisSnapshot {
  readonly claims: readonly WorldClaimRow[]
  readonly edges: readonly WorldMemoryEdge[]
  readonly activeConflicts: readonly MemoryConflictRow[]
}

export function worldAtlasGraphNode(c: WorldClaimRow, ordinal: number, cat = normalizeCategory(c.category ?? 'fact')): GraphNode {
  const stageLower = c.stage.toLowerCase()
  const status: GraphNodeStatus = stageLower === 'canonical'
    ? 'canonical'
    : stageLower === 'working'
      ? 'working'
      : 'consolidated'
  const tone: GraphTone = status === 'canonical' ? 'ok' : status === 'working' ? 'warn' : 'info'
  return {
    id: `wc:${c.claimId}`,
    rawId: c.claimId,
    kind: 'claim',
    clusterId: `wcat:${cat}`,
    category: cat,
    tag: `W${ordinal}`,
    title: worldAtlasClaimTitle(c.claim),
    subtitle: `${c.scope ?? 'workspace'} · 지지 ${c.supportCount}${c.hasSourceBound ? ' · Source-Bound' : ''}`,
    fullClaim: c.claim,
    status,
    tone,
    badge: c.stage,
    keepers: c.supportingKeepers,
    revision: c.revision,
    recordedAt: null,
    retrievedCount: null,
    basisLabel: c.hasSourceBound ? 'Source-Bound' : 'Ordinary',
    mergedFrom: [],
    revisedFrom: [],
    hasSourceBound: c.hasSourceBound,
    evidence: c.provenance ? { kind: 'world', provenance: c.provenance } : undefined,
  }
}

function groupWorldSynthesisClaims(claims: readonly WorldClaimRow[]) {
  const grouped = new Map<string, WorldClaimRow[]>()
  for (const claim of claims) {
    const cat = normalizeCategory(claim.category ?? 'fact')
    const arr = grouped.get(cat) ?? []
    arr.push(claim)
    grouped.set(cat, arr)
  }
  let seq = 1
  return [...grouped.entries()].sort((a, b) => a[0].localeCompare(b[0])).map(([cat, claims]) => {
    const cid = `wcat:${cat}`
    const items = claims.map((claim) => worldAtlasGraphNode(claim, seq++, cat))
    return { cat, cid, items }
  })
}

function layoutWorldSynthesisClaims(groups: ReturnType<typeof groupWorldSynthesisClaims>) {
  const colCount = Math.max(1, Math.min(3, groups.length))
  const clusterW = CARD_W + CLUSTER_PAD_X * 2
  const colHeights = new Array<number>(colCount).fill(LAYOUT_PAD)
  const clusters: GraphClusterBox[] = []
  const nodes: GraphNodeBox[] = []
  for (const { cat, cid, items } of groups) {
    let bestCol = 0
    for (let c = 1; c < colCount; c += 1) {
      if (colHeights[c]! < colHeights[bestCol]!) bestCol = c
    }
    const cx = LAYOUT_PAD + bestCol * (clusterW + CLUSTER_GAP_X)
    const cy = colHeights[bestCol]!
    const ch = CLUSTER_HEAD_H + items.length * CARD_H + Math.max(0, items.length - 1) * CARD_GAP_Y + CLUSTER_PAD_BOTTOM
    items.forEach((node, idx) => nodes.push({
      ...node, x: cx + CLUSTER_PAD_X, y: cy + CLUSTER_HEAD_H + idx * (CARD_H + CARD_GAP_Y),
      w: CARD_W, h: CARD_H,
    }))
    clusters.push({
      id: cid,
      label: cat,
      subtitle: `${items.length}건`,
      tone: toneForCategory(cat),
      pendingMolt: false,
      x: cx,
      y: cy,
      w: clusterW,
      h: ch,
      nodeIds: items.map(({ id }) => id),
    })
    colHeights[bestCol] = cy + ch + CLUSTER_GAP_Y
  }

  const width = Math.max(640, LAYOUT_PAD * 2 + colCount * clusterW + Math.max(0, colCount - 1) * CLUSTER_GAP_X)
  const height = Math.max(300, Math.max(...colHeights, LAYOUT_PAD) + LAYOUT_PAD)

  return { width, height, clusters, nodes }
}

interface EncodedWorldNodeId {
  readonly id: string
  readonly quoted: string
}

export function worldAtlasClaimTitle(claim: string): string {
  return truncateText(claim, 68)
}

export function worldAtlasSubtitle(claims: number, relations: number, conflicts: number): string {
  return `주장 ${claims}건 · 관계 ${relations}건 · 충돌 ${conflicts}건`
}

export type WorldAtlasPlacementNode = Pick<GraphNode, 'id' | 'rawId' | 'title' | 'category' | 'clusterId'>
export type WorldAtlasPlacementEdge = Pick<GraphEdge, 'fromId' | 'toId' | 'kind'>
export interface WorldAtlasPlacementTopology {
  readonly mode: MemoryGraphLayout['mode']
  readonly nodes: readonly WorldAtlasPlacementNode[]
  readonly edges: readonly WorldAtlasPlacementEdge[]
}

type WorldAtlasClaim = Pick<WorldClaimRow, 'claimId' | 'category'> & { readonly title: string }
type WorldRelationInput = Pick<WorldMemoryEdge, 'kind' | 'fromFactId' | 'toFactId' | 'createdSeq'>
type WorldConflictInput = Pick<MemoryConflictRow, 'conflictId'>

export interface WorldAtlasGeometrySnapshot {
  readonly claims: readonly WorldAtlasClaim[]
  readonly edges: readonly WorldRelationInput[]
  readonly activeConflicts: readonly WorldConflictInput[]
}

function encodeWorldNodeId(claimId: string): EncodedWorldNodeId {
  const id = `wc:${claimId}`
  return { id, quoted: JSON.stringify(id) }
}

function worldConflictKey(from: EncodedWorldNodeId, to: EncodedWorldNodeId): string {
  return from.id < to.id ? `[${from.quoted},${to.quoted}]` : `[${to.quoted},${from.quoted}]`
}

function worldRelationKey(from: EncodedWorldNodeId, to: EncodedWorldNodeId, kind: WorldEdgeKind): string {
  return `[${from.quoted},${to.quoted},"${kind}"]`
}

function worldRecordedEdge(
  relation: WorldMemoryEdge, from: EncodedWorldNodeId, to: EncodedWorldNodeId, key: string,
): GraphEdge {
  const { kind, createdSeq, reason } = relation
  return {
    id: `we:${key}`,
    fromId: from.id,
    toId: to.id,
    kind,
    label: labelForWorldEdgeKind(kind),
    reason: reason || undefined,
    ...(kind === 'supersedes' && createdSeq !== null && Number.isSafeInteger(createdSeq) && createdSeq > 0
      ? { replacementRevision: { seq: createdSeq, factId: relation.fromFactId } }
      : {}),
    dashed: kind === 'contradicts',
    tone: kind === 'contradicts' ? 'err' : kind === 'synthesizes_from' ? 'brass' : 'info',
  }
}

function worldArchivedConflict(
  conflict: MemoryConflictRow, from: EncodedWorldNodeId, to: EncodedWorldNodeId, key: string,
): GraphEdge {
  return {
    id: `we-cf:${key}`,
    fromId: from.id,
    toId: to.id,
    kind: 'contradicts',
    label: '충돌',
    reason: conflict.description || undefined,
    dashed: true,
    tone: 'err',
  }
}

function relationSourceId(relation: WorldRelationInput): string {
  return relation.kind === 'contradicts' ? relation.fromFactId : relation.toFactId
}

function relationTargetId(relation: WorldRelationInput): string {
  return relation.kind === 'contradicts' ? relation.toFactId : relation.fromFactId
}

function archivedConflictEndpoints(conflict: WorldConflictInput) {
  return conflict.conflictId.split(':')
}

export function matchesWorldAtlasEndpoints(
  snapshot: WorldSynthesisSnapshot, ordinal: number, from: string, to: string,
): boolean {
  if (ordinal < 0) {
    const conflict = snapshot.activeConflicts[-ordinal - 1]
    if (!conflict) return false
    const [source, target] = archivedConflictEndpoints(conflict)
    return source === from && target === to
  }
  const relation = snapshot.edges[ordinal]
  return relation !== undefined && relationSourceId(relation) === from && relationTargetId(relation) === to
}

/** A nonnegative ordinal addresses a recorded relation. A negative one addresses a fallback conflict. */
export function readWorldAtlasRelation(
  snapshot: WorldSynthesisSnapshot, ordinal: number, fromClaimId: string, toClaimId: string,
): GraphEdge {
  const from = encodeWorldNodeId(fromClaimId)
  const to = encodeWorldNodeId(toClaimId)
  if (ordinal < 0) return worldArchivedConflict(snapshot.activeConflicts[-ordinal - 1]!, from, to, worldConflictKey(from, to))
  const relation = snapshot.edges[ordinal]!
  return worldRecordedEdge(relation, from, to, worldRelationKey(from, to, relation.kind))
}

function admitWorldRelationPlan<Relation>(
  { claims, edges: relations, activeConflicts }: Omit<WorldAtlasGeometrySnapshot, 'claims'>
    & { readonly claims: readonly Pick<WorldAtlasClaim, 'claimId'>[] },
  edge: (ordinal: number, from: EncodedWorldNodeId, to: EncodedWorldNodeId, key: string, kind: WorldEdgeKind) => Relation,
) {
  // The graph ID remains the JSON tuple of the endpoints and kind. Encode
  // each endpoint once even when many relations refer to it.
  const claimsById = new Map(claims.map(({ claimId }) => [claimId, encodeWorldNodeId(claimId)]))
  const plan: Relation[] = []
  const seen = new Set<string>()
  const declaredConflicts = new Set<string>()
  let conflictsCount = 0

  const sourceOrder = relations.map((_, ordinal) => ordinal)
  // The ledger presents edges in recorded order. Keep that order stable across refreshed snapshots.
  sourceOrder.sort((leftOrdinal, rightOrdinal) => {
    const left = relations[leftOrdinal]!
    const right = relations[rightOrdinal]!
    return (left.createdSeq ?? Number.MAX_SAFE_INTEGER) - (right.createdSeq ?? Number.MAX_SAFE_INTEGER)
      || left.fromFactId.localeCompare(right.fromFactId)
      || left.toFactId.localeCompare(right.toFactId)
      || left.kind.localeCompare(right.kind)
  })
  for (const ordinal of sourceOrder) {
    const e = relations[ordinal]!
    const isConflict = e.kind === 'contradicts'
    // World records which fact refines, supersedes or synthesizes another.
    // The map points from the earlier/source fact to the resulting fact.
    const from = claimsById.get(relationSourceId(e))
    const to = claimsById.get(relationTargetId(e))
    if (!from || !to) continue
    const key = worldRelationKey(from, to, e.kind)
    if (seen.has(key)) continue
    seen.add(key)
    if (isConflict) {
      declaredConflicts.add(worldConflictKey(from, to))
      conflictsCount += 1
    }
    plan.push(edge(ordinal, from, to, key, e.kind))
  }

  // Fallback for legacy ledgers without MVCC edges: link competing claims from activeConflicts
  for (const [ordinal, conflict] of activeConflicts.entries()) {
    const [fromId, toId] = archivedConflictEndpoints(conflict)
    if (!fromId || !toId) continue
    const from = claimsById.get(fromId)
    const to = claimsById.get(toId)
    if (!from || !to) continue
    const key = worldConflictKey(from, to)
    if (declaredConflicts.has(key)) continue
    declaredConflicts.add(key)
    conflictsCount += 1
    plan.push(edge(-ordinal - 1, from, to, key, 'contradicts'))
  }

  return { plan, conflictsCount }
}

function admitWorldRelations(snapshot: WorldSynthesisSnapshot) {
  const { plan: edges, conflictsCount } = admitWorldRelationPlan(snapshot, (ordinal, from, to, key) => ordinal < 0
    ? worldArchivedConflict(snapshot.activeConflicts[-ordinal - 1]!, from, to, key)
    : worldRecordedEdge(snapshot.edges[ordinal]!, from, to, key))
  return { edges, conflictsCount }
}

/** Geometry needs only the ordering coordinates and compact claim headers. */
export function prepareWorldAtlasTopology(snapshot: WorldAtlasGeometrySnapshot) {
  const { plan: edges, conflictsCount } = admitWorldRelationPlan(snapshot, (ordinal, from, to, _key, kind) =>
    ({ ordinal, fromId: from.id, toId: to.id, kind }))
  const categories = new Map<string, WorldAtlasPlacementNode[]>()
  for (const { claimId, title, category } of snapshot.claims) {
    const normalized = normalizeCategory(category ?? 'fact')
    const node = { id: `wc:${claimId}`, rawId: claimId, title, category: normalized, clusterId: `wcat:${normalized}` }
    const group = categories.get(normalized)
    if (group) group.push(node)
    else categories.set(normalized, [node])
  }
  const nodes = [...categories.entries()].sort(([left], [right]) => left.localeCompare(right)).flatMap(([, group]) => group)
  return {
    mode: 'world' as const, nodes, conflictsCount, categoryCount: categories.size,
    edges,
  }
}

function formatWorldTopology(
  claims: readonly WorldClaimRow[],
  readRelations: () => { readonly edges: readonly GraphEdge[]; readonly conflictsCount: number },
): WorldMemoryTopology {
  let geometry: ReturnType<typeof layoutWorldSynthesisClaims> | undefined
  let groups: ReturnType<typeof groupWorldSynthesisClaims> | undefined
  let nodes: readonly GraphNode[] | undefined
  const readGroups = () => groups ??= groupWorldSynthesisClaims(claims)
  const readGeometry = () => geometry ??= layoutWorldSynthesisClaims(readGroups())
  return {
    mode: 'world',
    title: '월드 메모리 종합 · 충돌 그래프',
    get subtitle() {
      const { edges, conflictsCount } = readRelations()
      return worldAtlasSubtitle(claims.length, edges.length, conflictsCount)
    },
    get width() { return readGeometry().width },
    get height() { return readGeometry().height },
    get clusters() { return readGeometry().clusters },
    get nodes() { return nodes ??= readGroups().flatMap(({ items }) => items) },
    get edges() { return readRelations().edges },
    notes: [],
    get stats() {
      const { edges, conflictsCount } = readRelations()
      return {
        clusters: readGroups().length,
        nodes: claims.length,
        edges: edges.length,
        conflictsOrInvalidations: conflictsCount,
        mergesOrRevisions: edges.length - conflictsCount,
      }
    },
  }
}

export function buildWorldSynthesisGraphLayout(input: WorldSynthesisSnapshot & {
  readonly categoryFilter?: string | null
  readonly claimIds?: ReadonlySet<string>
}): MemoryGraphLayout {
  const catFilter = input.categoryFilter ? normalizeCategory(input.categoryFilter) : null
  const prepared = prepareWorldSynthesisGraph(input)
  let source = prepared.layout
  if (input.claimIds) source = prepared.project(input.claimIds)
  else if (catFilter) {
    const connected = connectedMemoryIds(
      new Set(input.claims.filter((claim) => normalizeCategory(claim.category ?? 'fact') === catFilter)
        .map((claim) => `wc:${claim.claimId}`)),
      prepared.layout.edges.map(({ fromId, toId }) => [fromId, toId] as const),
    )
    source = prepared.project(new Set(input.claims.filter((claim) => connected.has(`wc:${claim.claimId}`))
      .map((claim) => claim.claimId)))
  }
  const visible = new Set(source.nodes.map((node) => node.rawId))
  const geometry = layoutWorldSynthesisClaims(groupWorldSynthesisClaims(input.claims.filter((claim) => visible.has(claim.claimId))))
  const nodes = new Map(geometry.nodes.map((node) => [node.id, node]))
  return {
    mode: source.mode, title: source.title, subtitle: source.subtitle, notes: source.notes, stats: source.stats,
    ...geometry,
    edges: source.edges.map((edge) => ({ ...edge, ...makeEdgePath(nodes.get(edge.fromId)!, nodes.get(edge.toId)!) })),
  }
}

/** Admit each public relation once. Drawing surfaces add their own paths. */
export function prepareWorldSynthesisGraph(snapshot: WorldSynthesisSnapshot) {
  const { claims } = snapshot
  let admitted: ReturnType<typeof admitWorldRelations> | undefined
  const layout = formatWorldTopology(claims, () => admitted ??= admitWorldRelations(snapshot))
  return {
    layout,
    project(visible: ReadonlySet<string>): WorldMemoryTopology {
      const selected = claims.filter((claim) => visible.has(claim.claimId))
      if (selected.length === claims.length) return layout
      if (selected.length === 0) return formatWorldTopology(selected, () => ({ edges: [], conflictsCount: 0 }))
      const nodeIds = new Set(selected.map((claim) => `wc:${claim.claimId}`))
      const edges: GraphEdge[] = []
      let conflictsCount = 0
      for (const edge of layout.edges) {
        if (!nodeIds.has(edge.fromId) || !nodeIds.has(edge.toId)) continue
        if (edge.kind === 'contradicts') conflictsCount += 1
        edges.push(edge)
      }
      const relations = { edges, conflictsCount }
      return formatWorldTopology(selected, () => relations)
    },
  }
}

function escapeMermaid(text: string): string {
  return text
    .replace(/[\r\n\t]+/g, ' ')
    .replace(/"/g, "'")
    .replace(/[<>]/g, ' ')
    .replace(/[|]/g, '/')
    .replace(/\s+/g, ' ')
    .trim()
}

export function generateMemoryMermaid(layout: MemoryGraphLayout | WorldMemoryTopology, highlightedClaimIds?: ReadonlySet<string>): string {
  const lines: string[] = ['flowchart TD']
  if (layout.nodes.length === 0) {
    lines.push('  Empty["관측된 메모리 노드가 없습니다"]')
    return lines.join('\n')
  }

  const idToMermaid = new Map<string, string>()
  layout.nodes.forEach((n, idx) => {
    idToMermaid.set(n.id, `N${idx}`)
  })

  const grouped = new Map<string, GraphNode[]>()
  for (const n of layout.nodes) {
    const cid = n.clusterId ?? '__root'
    const arr = grouped.get(cid) ?? []
    arr.push(n)
    grouped.set(cid, arr)
  }

  const formatNodeLine = (n: GraphNode, indent: string): string => {
    const mid = idToMermaid.get(n.id)!
    const scopeLabel = highlightedClaimIds ? highlightedClaimIds.has(n.rawId) ? ' · 직접 일치' : ' · 연결된 기억' : ''
    const label = escapeMermaid(`${n.tag} · ${n.badge}${scopeLabel}: ${truncateText(n.fullClaim, 46)}`)
    return n.kind === 'event' ? `${indent}${mid}["${label}"]` : `${indent}${mid}("${label}")`
  }

  const emittedClusterIds = new Set<string>()
  layout.clusters.forEach((c, ci) => {
    emittedClusterIds.add(c.id)
    const members = grouped.get(c.id) ?? []
    if (members.length === 0) return
    lines.push(`  subgraph C${ci}["${escapeMermaid(c.label)} (${members.length})"]`)
    for (const n of members) {
      lines.push(formatNodeLine(n, '    '))
    }
    lines.push('  end')
  })

  // Emit any unclustered nodes (`clusterId === null` or cluster absent) so edges never dangle
  for (const [cid, members] of grouped.entries()) {
    if (emittedClusterIds.has(cid)) continue
    for (const n of members) {
      lines.push(formatNodeLine(n, '  '))
    }
  }

  for (const e of layout.edges) {
    const src = idToMermaid.get(e.fromId)
    const dst = idToMermaid.get(e.toId)
    if (!src || !dst) continue
    const arrow = e.kind === 'contradicts' ? '-.-' : e.dashed ? '-.->' : '-->'
    if (e.label) {
      lines.push(`  ${src} ${arrow}|"${escapeMermaid(e.label)}"| ${dst}`)
    } else {
      lines.push(`  ${src} ${arrow} ${dst}`)
    }
  }

  return lines.join('\n')
}

export function parseStructuredDiffEntry(
  raw: unknown,
  kind: 'added' | 'updated' | 'retracted',
  idx: number,
): WorldDiffStructuredEntry {
  const rawJson = JSON.stringify(raw, null, 2) ?? String(raw)
  if (typeof raw === 'string') {
    const text = raw.trim()
    return {
      key: `${kind}:${idx}`,
      kind,
      factId: null,
      summary: text || `항목 #${idx + 1}`,
      beforeText: kind === 'retracted' ? text : null,
      afterText: kind === 'retracted' ? null : text,
      authorKeeper: null,
      recordedAt: null,
      timestampSec: null,
      seq: null,
      rawJson,
    }
  }

  const rec = asRecord(raw)
  if (!rec) {
    return {
      key: `${kind}:${idx}`,
      kind,
      factId: null,
      summary: `항목 #${idx + 1}`,
      beforeText: null,
      afterText: null,
      authorKeeper: null,
      recordedAt: null,
      timestampSec: null,
      seq: null,
      rawJson,
    }
  }

  const factId = asNonEmptyString(rec.fact_id) ?? asNonEmptyString(rec.claim_id) ?? asNonEmptyString(rec.id)
  const beforeRec = asRecord(rec.before)
  const afterRec = asRecord(rec.after)
  const beforeText = asNonEmptyString(rec.before_text)
    ?? asNonEmptyString(rec.previous_claim)
    ?? (beforeRec ? asNonEmptyString(beforeRec.claim) ?? asNonEmptyString(beforeRec.text) : asNonEmptyString(rec.before))
  const afterText = asNonEmptyString(rec.claim_text)
    ?? asNonEmptyString(rec.claim)
    ?? (afterRec ? asNonEmptyString(afterRec.claim) ?? asNonEmptyString(afterRec.text) : asNonEmptyString(rec.after))
  const authorKeeper = asNonEmptyString(rec.author_keeper) ?? asNonEmptyString(rec.keeper) ?? asNonEmptyString(rec.actor)
  const recordedAt = asNonEmptyString(rec.recorded_at)
  let timestampSec = asFiniteNumber(rec.ts) ?? asFiniteNumber(rec.recorded_at_unix)
  if (timestampSec === null && recordedAt) {
    const ms = Date.parse(recordedAt)
    if (Number.isFinite(ms)) timestampSec = ms / 1000
  }
  const seq = asFiniteNumber(rec.seq)
  const summaryNote = asNonEmptyString(rec.summary) ?? asNonEmptyString(rec.title)
  const primary = afterText ?? beforeText ?? summaryNote ?? factId ?? `항목 #${idx + 1}`
  const summary = summaryNote && afterText && summaryNote !== afterText
    ? `${summaryNote} · ${truncateText(afterText, 92)}`
    : truncateText(primary, 120)

  return {
    key: `${kind}:${factId ?? idx}:${seq ?? idx}`,
    kind,
    factId,
    summary,
    beforeText: kind === 'retracted' ? (beforeText ?? afterText) : beforeText,
    afterText: kind === 'retracted' ? null : afterText,
    authorKeeper,
    recordedAt,
    timestampSec,
    seq,
    rawJson,
  }
}

/**
 * Computes the exact time-bucket size (seconds) used by `buildMemoryFlowSeries`
 * (`types.ts:1049-1050`: 6h for >3d, 1h for >=2h, 1m otherwise), or `null` when
 * there are no valid revision timestamps.
 */
export function computeWorldFlowBucketSizeSec(
  revisions: readonly { readonly recordedAt: string }[],
): number | null {
  let minTs = Infinity
  let maxTs = -Infinity
  for (const r of revisions) {
    const ts = Math.floor((Date.parse(r.recordedAt) || 0) / 1000)
    if (ts > 0) {
      if (ts < minTs) minTs = ts
      if (ts > maxTs) maxTs = ts
    }
  }
  if (!Number.isFinite(minTs) || !Number.isFinite(maxTs)) return null
  const spanSec = maxTs - minTs
  return spanSec > 3 * 86_400 ? 21_600 : spanSec >= 7200 ? 3600 : 60
}

/**
 * Filters a structured World Diff entry against a chart brush range using the
 * exact same bucket start key (`floor(floor(ts) / bucketSize) * bucketSize`)
 * plotted by `buildMemoryFlowSeries`. Entries without a timestamp stay visible.
 */
export function matchesWorldFlowBrushRange(
  timestampSec: number | null,
  brushRange: UPlotBrushRange | null,
  bucketSizeSec: number | null,
): boolean {
  if (!brushRange || timestampSec === null) return true
  const sec = Math.floor(timestampSec)
  const key = bucketSizeSec && bucketSizeSec > 0
    ? Math.floor(sec / bucketSizeSec) * bucketSizeSec
    : sec
  return key >= brushRange.fromSec && key <= brushRange.toSec
}
