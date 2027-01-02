/**
 * Pure deterministic, cycle-safe layout and presentation model for
 * `Query.causalWaterfall`.
 */

import { SERVER_BOOTING_CODE } from '../../core/server-boot'
import type { ApiError } from '../../core/transport'
import { formatMs } from '../../lib/format-metrics'
import { formatDateTimeKo, formatTimeHms } from '../../lib/format-time'
import type {
  CausalWaterfallData,
  CausalWaterfallEdgeData,
  CausalWaterfallEdgeKind,
  CausalWaterfallGapKind,
  CausalWaterfallNodeData,
  CausalWaterfallNodeKind,
} from './keeper-causal-waterfall-relay'

export const CAUSAL_WATERFALL_TRUNCATED_NOTICE = '상한에 도달해 일부 노드만 표시됩니다'

export interface CausalWaterfallBadgeMeta {
  readonly label: string
  readonly tone: 'info' | 'brass' | 'ok' | 'warn' | 'default'
}

export const NODE_KIND_META: Readonly<Record<CausalWaterfallNodeKind, CausalWaterfallBadgeMeta>> = {
  TURN: { label: '턴', tone: 'info' },
  PATCHBAY_PASSAGE: { label: 'Patchbay', tone: 'brass' },
  VERIFICATION: { label: '검증', tone: 'ok' },
  GAP: { label: '결손', tone: 'warn' },
  UNKNOWN: { label: '기타', tone: 'default' },
}

export const EDGE_KIND_LABELS: Readonly<Record<CausalWaterfallEdgeKind, string>> = {
  DELEGATION: '위임',
  DELEGATE_COMPLETION: '위임 완료',
  PATCHBAY_DELIVERY: 'Patchbay 전달',
  PATCHBAY_WAKE: 'Patchbay 깨움',
  VERIFICATION_SUBMISSION: '검증 요청',
  VERIFICATION_FOLLOWUP: '검증 후속',
  UNKNOWN: '연결',
}

export const GAP_REASON_LABELS: Readonly<Record<CausalWaterfallGapKind, string>> = {
  MISSING: '권한 범위 내 기록 없음 (MISSING)',
  UNREADABLE: '권한 범위 내 기록 해독 불가 (UNREADABLE)',
  UNKNOWN: '권한 범위 내 기록 확인 불가',
}

export interface CausalWaterfallExtraRef {
  readonly targetId: string
  readonly targetLabel: string
  readonly kind: CausalWaterfallEdgeKind
  readonly isCycle: boolean
}

export interface CausalWaterfallRow {
  readonly node: CausalWaterfallNodeData
  readonly indent: number
  readonly isRoot: boolean
  readonly incomingEdge: CausalWaterfallEdgeKind | null
  readonly incomingParentId: string | null
  readonly extraRefs: readonly CausalWaterfallExtraRef[]
  readonly unattached: boolean
}

export interface CausalWaterfallLayout {
  readonly rows: readonly CausalWaterfallRow[]
  readonly hasCycle: boolean
  readonly hasUnattached: boolean
}

export type CausalJumpAction =
  | { readonly kind: 'none' }
  | { readonly kind: 'same_keeper'; readonly turnRef: string }
  | { readonly kind: 'other_keeper'; readonly keeper: string; readonly turnRef: string }

function compareNullableTime(a: number | null, b: number | null): number {
  if (a === null && b === null) return 0
  if (a === null) return 1
  if (b === null) return -1
  return a - b
}

function compareNodesDeterministically(a: CausalWaterfallNodeData, b: CausalWaterfallNodeData): number {
  const byTime = compareNullableTime(a.recordedAt, b.recordedAt)
  if (byTime !== 0) return byTime
  if (a.depth !== b.depth) return a.depth - b.depth
  return a.id.localeCompare(b.id)
}

function shortNodeLabel(node: CausalWaterfallNodeData | undefined, fallbackId: string): string {
  if (!node) return fallbackId
  if (node.turnRef) return `${node.keeper} · ${node.turnRef}`
  if (node.verificationId) return `${node.keeper} · ${node.verificationId}`
  if (node.patchId) return `${node.keeper} · ${node.patchId}`
  return `${node.keeper} (${node.id})`
}

/**
 * Computes the undirected connected component containing `rootId` so rows in
 * the focal causal component always appear before any detached nodes.
 */
function componentContaining(
  rootId: string,
  nodeMap: ReadonlyMap<string, CausalWaterfallNodeData>,
  edges: readonly CausalWaterfallEdgeData[],
): ReadonlySet<string> {
  const component = new Set<string>()
  if (!nodeMap.has(rootId)) return component
  const undirected = new Map<string, string[]>()
  for (const edge of edges) {
    if (!nodeMap.has(edge.parentId) || !nodeMap.has(edge.childId)) continue
    let fromList = undirected.get(edge.parentId)
    if (!fromList) {
      fromList = []
      undirected.set(edge.parentId, fromList)
    }
    fromList.push(edge.childId)
    let toList = undirected.get(edge.childId)
    if (!toList) {
      toList = []
      undirected.set(edge.childId, toList)
    }
    toList.push(edge.parentId)
  }
  const queue = [rootId]
  component.add(rootId)
  while (queue.length > 0) {
    const cur = queue.shift()!
    for (const neighbor of undirected.get(cur) ?? []) {
      if (!component.has(neighbor)) {
        component.add(neighbor)
        queue.push(neighbor)
      }
    }
  }
  return component
}

/**
 * Deterministic, cycle-safe causal waterfall layout.
 *
 * - Causal edges point from cause (`parentId`) to effect (`childId`).
 * - Starts from causal origins (nodes with zero incoming edges), prioritizing
 *   the connected component containing `rootId` so upstream ancestors lead
 *   naturally into the focal turn and onward to its downstream effects.
 * - Handles directed cycles without infinite recursion: back-edges and
 *   convergent edges are captured in `extraRefs` rather than re-expanding
 *   already visited subtrees.
 * - Surfaces any remaining unvisited nodes (e.g. pure cycles or disconnected
 *   nodes returned by the server) deterministically so no node is dropped.
 */
export function layoutCausalWaterfall(data: CausalWaterfallData): CausalWaterfallLayout {
  const nodeMap = new Map<string, CausalWaterfallNodeData>()
  for (const node of data.nodes) {
    if (!nodeMap.has(node.id)) {
      nodeMap.set(node.id, node)
    }
  }

  const outgoing = new Map<string, CausalWaterfallEdgeData[]>()
  const incomingCount = new Map<string, number>()
  for (const id of nodeMap.keys()) {
    incomingCount.set(id, 0)
  }

  const validEdges: CausalWaterfallEdgeData[] = []
  const seenEdgeKeys = new Set<string>()
  for (const edge of data.edges) {
    if (!nodeMap.has(edge.parentId) || !nodeMap.has(edge.childId)) continue
    const key = `${edge.parentId}\0${edge.childId}\0${edge.kind}`
    if (seenEdgeKeys.has(key)) continue
    seenEdgeKeys.add(key)
    validEdges.push(edge)
    let list = outgoing.get(edge.parentId)
    if (!list) {
      list = []
      outgoing.set(edge.parentId, list)
    }
    list.push(edge)
    if (edge.parentId !== edge.childId) {
      incomingCount.set(edge.childId, (incomingCount.get(edge.childId) ?? 0) + 1)
    }
  }

  for (const list of outgoing.values()) {
    list.sort((a, b) => {
      const childA = nodeMap.get(a.childId)!
      const childB = nodeMap.get(b.childId)!
      const cmp = compareNodesDeterministically(childA, childB)
      if (cmp !== 0) return cmp
      return a.kind.localeCompare(b.kind)
    })
  }

  const rootComponent = componentContaining(data.rootId, nodeMap, validEdges)
  const hasRootNode = nodeMap.has(data.rootId)

  const compareEntryPriority = (a: CausalWaterfallNodeData, b: CausalWaterfallNodeData): number => {
    const aInComp = rootComponent.has(a.id) ? 0 : 1
    const bInComp = rootComponent.has(b.id) ? 0 : 1
    if (aInComp !== bInComp) return aInComp - bInComp
    if (a.id === data.rootId && b.id !== data.rootId) return -1
    if (b.id === data.rootId && a.id !== data.rootId) return 1
    return compareNodesDeterministically(a, b)
  }

  const causalOrigins = [...nodeMap.values()]
    .filter((node) => (incomingCount.get(node.id) ?? 0) === 0)
    .sort(compareEntryPriority)

  const visited = new Set<string>()
  const activeStack = new Set<string>()
  const rows: CausalWaterfallRow[] = []
  let hasCycle = false
  let hasUnattached = false

  const visit = (
    nodeId: string,
    indent: number,
    incomingEdge: CausalWaterfallEdgeKind | null,
    incomingParentId: string | null,
  ): void => {
    if (visited.has(nodeId)) return
    const node = nodeMap.get(nodeId)
    if (!node) return

    visited.add(nodeId)
    activeStack.add(nodeId)

    const unattached = hasRootNode && !rootComponent.has(nodeId)
    if (unattached) hasUnattached = true

    const extraRefs: CausalWaterfallExtraRef[] = []
    const rowIndex = rows.length
    rows.push({
      node,
      indent,
      isRoot: nodeId === data.rootId,
      incomingEdge,
      incomingParentId,
      extraRefs,
      unattached,
    })

    const children = outgoing.get(nodeId) ?? []
    for (const edge of children) {
      if (edge.childId === nodeId || activeStack.has(edge.childId)) {
        hasCycle = true
        extraRefs.push({
          targetId: edge.childId,
          targetLabel: shortNodeLabel(nodeMap.get(edge.childId), edge.childId),
          kind: edge.kind,
          isCycle: true,
        })
      } else if (visited.has(edge.childId)) {
        extraRefs.push({
          targetId: edge.childId,
          targetLabel: shortNodeLabel(nodeMap.get(edge.childId), edge.childId),
          kind: edge.kind,
          isCycle: false,
        })
      } else {
        visit(edge.childId, indent + 1, edge.kind, nodeId)
      }
    }

    // Re-snapshot row with frozen extraRefs if needed (array already attached by ref).
    rows[rowIndex] = {
      ...rows[rowIndex]!,
      extraRefs,
    }
    activeStack.delete(nodeId)
  }

  for (const origin of causalOrigins) {
    if (!visited.has(origin.id)) {
      visit(origin.id, 0, null, null)
    }
  }

  // If `rootId` was inside a cycle with no zero-in-degree ancestor, visit it first.
  if (hasRootNode && !visited.has(data.rootId)) {
    visit(data.rootId, 0, null, null)
  }

  const remaining = [...nodeMap.values()]
    .filter((node) => !visited.has(node.id))
    .sort(compareEntryPriority)

  for (const node of remaining) {
    if (!visited.has(node.id)) {
      visit(node.id, 0, null, null)
    }
  }

  return { rows, hasCycle, hasUnattached }
}

/**
 * Determines whether a node exposes a safe turn-inspection jump action.
 *
 * MASC Q5 Privacy Invariant:
 * - Only `TURN` nodes with an explicit `turnRef` are jumpable.
 * - Cross-Keeper jumps are ONLY permitted when `node.keeper` is present in the
 *   caller's currently visible keeper list (`visibleKeepers`). Never link to
 *   or probe Keepers outside the caller's visible list.
 */
export function resolveCausalJumpAction(
  node: CausalWaterfallNodeData,
  currentKeeper: string,
  currentTurnRef: string | null,
  visibleKeepers: ReadonlySet<string> | undefined,
): CausalJumpAction {
  if (node.kind !== 'TURN' || node.turnRef === null) return { kind: 'none' }
  if (node.keeper === currentKeeper) {
    if (node.turnRef === currentTurnRef) return { kind: 'none' }
    return { kind: 'same_keeper', turnRef: node.turnRef }
  }
  if (visibleKeepers?.has(node.keeper)) {
    return { kind: 'other_keeper', keeper: node.keeper, turnRef: node.turnRef }
  }
  return { kind: 'none' }
}

export function formatCausalRecordedAt(recordedAt: number | null): {
  readonly short: string
  readonly title: string
} | null {
  if (recordedAt === null || !Number.isFinite(recordedAt)) return null
  return {
    short: formatTimeHms(recordedAt),
    title: formatDateTimeKo(recordedAt, true),
  }
}

export function formatCausalLatency(latencyMs: number | null): string | null {
  if (latencyMs === null || !Number.isFinite(latencyMs) || latencyMs < 0) return null
  return formatMs(latencyMs)
}

export type CausalWaterfallErrorKind =
  | 'forbidden'
  | 'invalid_turn_ref'
  | 'storage_unavailable'
  | 'transient'
  | 'other'

export interface CausalWaterfallErrorPresentation {
  readonly kind: CausalWaterfallErrorKind
  readonly message: string
}

/**
 * Classifies and sanitizes `Query.causalWaterfall` transport / GraphQL errors
 * so raw stack traces, file paths, or server internals are never echoed to the
 * user while distinguishing transient storage unavailability (`UNAVAILABLE`)
 * from invalid/noncanonical `turnRef` (`graphql_error`, non-retryable).
 */
export function presentCausalWaterfallError(error: ApiError): CausalWaterfallErrorPresentation {
  if (error.code === SERVER_BOOTING_CODE) {
    return { kind: 'transient', message: '서버가 준비되는 중입니다. 잠시 후 다시 시도하세요.' }
  }
  switch (error.kind) {
    case 'unauthorized':
    case 'forbidden':
      return { kind: 'forbidden', message: '현재 권한으로는 이 턴의 인과 흐름을 조회할 수 없습니다.' }
    case 'not_found':
      return { kind: 'other', message: '선택한 턴의 인과 흐름 기록을 찾을 수 없습니다.' }
    case 'timeout':
      return { kind: 'transient', message: '인과 흐름 조회 시간이 초과되었습니다. 잠시 후 다시 시도하세요.' }
    case 'network':
      return { kind: 'transient', message: '서버에 연결하지 못해 인과 흐름을 불러오지 못했습니다.' }
    case 'decode':
      return { kind: 'other', message: '인과 흐름 응답을 해석하지 못했습니다.' }
    case 'validation':
      return {
        kind: 'invalid_turn_ref',
        message: '선택한 턴 참조 형식이 올바르지 않습니다. 다른 턴을 선택해 주세요.',
      }
    case 'server':
      if (error.code === 'graphql_unavailable') {
        return {
          kind: 'storage_unavailable',
          message: '인과 기록 저장소를 일시적으로 읽을 수 없습니다. 새로고침으로 같은 턴을 다시 시도하세요.',
        }
      }
      if (error.code === 'graphql_error' && !error.retryable) {
        return {
          kind: 'invalid_turn_ref',
          message: '선택한 턴 참조가 올바르지 않아 인과 흐름을 조회할 수 없습니다. 다른 턴을 선택해 주세요.',
        }
      }
      return { kind: 'other', message: '인과 흐름을 불러오지 못했습니다. 잠시 후 다시 시도하세요.' }
    default:
      return { kind: 'other', message: '인과 흐름을 불러오지 못했습니다. 잠시 후 다시 시도하세요.' }
  }
}

export function formatCausalWaterfallError(error: ApiError): string {
  return presentCausalWaterfallError(error).message
}

/**
 * Sanitizes `/turn-records` lookup failures when populating the turn picker on
 * the Causal Waterfall tab (never misclassified as an invalid `turnRef`).
 */
export function presentCausalTurnListError(error: ApiError): CausalWaterfallErrorPresentation {
  if (error.code === SERVER_BOOTING_CODE) {
    return { kind: 'transient', message: '서버가 준비되는 중입니다. 잠시 후 다시 시도하세요.' }
  }
  switch (error.kind) {
    case 'unauthorized':
    case 'forbidden':
      return { kind: 'forbidden', message: '현재 권한으로는 이 Keeper의 턴 목록을 조회할 수 없습니다.' }
    case 'timeout':
      return { kind: 'transient', message: '턴 목록 조회 시간이 초과되었습니다. 새로고침으로 다시 시도하세요.' }
    case 'network':
      return { kind: 'transient', message: '서버에 연결하지 못해 턴 목록을 불러오지 못했습니다.' }
    case 'decode':
      return { kind: 'other', message: '턴 목록 응답을 해석하지 못했습니다.' }
    default:
      return { kind: 'storage_unavailable', message: '턴 목록을 일시적으로 불러오지 못했습니다. 새로고침으로 다시 시도하세요.' }
  }
}
