/**
 * Relay GraphQL reader for `Query.causalWaterfall`.
 *
 * Uses `fetchRelaySnapshot(..., { noStore: true })` so scoped causal graphs
 * never persist in browser or shared Relay caches across session switches,
 * permission changes, or retries.
 */

import { graphql } from 'relay-runtime'
import type {
  CausalWaterfallEdgeKind as RelayCausalWaterfallEdgeKind,
  CausalWaterfallGap as RelayCausalWaterfallGap,
  CausalWaterfallNodeKind as RelayCausalWaterfallNodeKind,
  KeeperCausalWaterfallRelayQuery,
} from '../../__generated__/KeeperCausalWaterfallRelayQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'

export const DEFAULT_CAUSAL_SCOPE_NOTICE = '현재 권한 범위 내 이벤트만 표시'
export const DEFAULT_CAUSAL_MAX_DEPTH = 6
export const DEFAULT_CAUSAL_MAX_NODES = 64

export type CausalWaterfallNodeKind =
  | Exclude<RelayCausalWaterfallNodeKind, '%future added value'>
  | 'UNKNOWN'

export type CausalWaterfallGapKind =
  | Exclude<RelayCausalWaterfallGap, '%future added value'>
  | 'UNKNOWN'

export type CausalWaterfallEdgeKind =
  | Exclude<RelayCausalWaterfallEdgeKind, '%future added value'>
  | 'UNKNOWN'

export interface CausalWaterfallNodeData {
  readonly id: string
  readonly depth: number
  readonly keeper: string
  readonly kind: CausalWaterfallNodeKind
  readonly turnRef: string | null
  readonly recordedAt: number | null
  readonly requestLatencyMs: number | null
  readonly patchId: string | null
  readonly cableId: string | null
  readonly verificationId: string | null
  readonly gap: CausalWaterfallGapKind | null
}

export interface CausalWaterfallEdgeData {
  readonly parentId: string
  readonly childId: string
  readonly kind: CausalWaterfallEdgeKind
}

export interface CausalWaterfallData {
  readonly rootId: string
  readonly scopeNotice: string
  readonly truncated: boolean
  readonly nodes: readonly CausalWaterfallNodeData[]
  readonly edges: readonly CausalWaterfallEdgeData[]
}

const keeperCausalWaterfallRelayQuery = graphql`
  query KeeperCausalWaterfallRelayQuery(
    $keeper: String!
    $turnRef: String!
    $maxDepth: Int
    $maxNodes: Int
  ) {
    causalWaterfall(
      keeper: $keeper
      turnRef: $turnRef
      maxDepth: $maxDepth
      maxNodes: $maxNodes
    ) {
      rootId
      scopeNotice
      truncated
      nodes {
        id
        depth
        keeper
        kind
        turnRef
        recordedAt
        requestLatencyMs
        patchId
        cableId
        verificationId
        gap
      }
      edges {
        parentId
        childId
        kind
      }
    }
  }
`

function decodeNodeKind(raw: RelayCausalWaterfallNodeKind): CausalWaterfallNodeKind {
  switch (raw) {
    case 'TURN':
    case 'PATCHBAY_PASSAGE':
    case 'VERIFICATION':
    case 'GAP':
      return raw
    default:
      return 'UNKNOWN'
  }
}

function decodeGapKind(raw: RelayCausalWaterfallGap | null | undefined): CausalWaterfallGapKind | null {
  if (raw == null) return null
  switch (raw) {
    case 'MISSING':
    case 'UNREADABLE':
      return raw
    default:
      return 'UNKNOWN'
  }
}

function decodeEdgeKind(raw: RelayCausalWaterfallEdgeKind): CausalWaterfallEdgeKind {
  switch (raw) {
    case 'DELEGATION':
    case 'DELEGATE_COMPLETION':
    case 'PATCHBAY_DELIVERY':
    case 'PATCHBAY_WAKE':
    case 'VERIFICATION_SUBMISSION':
    case 'VERIFICATION_FOLLOWUP':
      return raw
    default:
      return 'UNKNOWN'
  }
}

function finiteOrNull(value: number | null | undefined): number | null {
  return typeof value === 'number' && Number.isFinite(value) ? value : null
}

function nonEmptyOrNull(value: string | null | undefined): string | null {
  if (typeof value !== 'string') return null
  const trimmed = value.trim()
  return trimmed.length > 0 ? trimmed : null
}

export function decodeCausalWaterfallResult(
  response: KeeperCausalWaterfallRelayQuery['response'],
): Result<CausalWaterfallData, ApiError> {
  const raw = response.causalWaterfall
  if (raw == null || typeof raw.rootId !== 'string' || !Array.isArray(raw.nodes) || !Array.isArray(raw.edges)) {
    return err(decodeFailed('인과 흐름 응답 형식이 올바르지 않습니다.', 'causal_waterfall_decode_error'))
  }

  const scopeNotice = typeof raw.scopeNotice === 'string' && raw.scopeNotice.trim().length > 0
    ? raw.scopeNotice.trim()
    : DEFAULT_CAUSAL_SCOPE_NOTICE

  const nodes: CausalWaterfallNodeData[] = raw.nodes.map((node) => ({
    id: node.id,
    depth: typeof node.depth === 'number' && Number.isFinite(node.depth) ? node.depth : 0,
    keeper: node.keeper,
    kind: decodeNodeKind(node.kind),
    turnRef: nonEmptyOrNull(node.turnRef),
    recordedAt: finiteOrNull(node.recordedAt),
    requestLatencyMs: finiteOrNull(node.requestLatencyMs),
    patchId: nonEmptyOrNull(node.patchId),
    cableId: nonEmptyOrNull(node.cableId),
    verificationId: nonEmptyOrNull(node.verificationId),
    gap: decodeGapKind(node.gap),
  }))

  const edges: CausalWaterfallEdgeData[] = raw.edges.map((edge) => ({
    parentId: edge.parentId,
    childId: edge.childId,
    kind: decodeEdgeKind(edge.kind),
  }))

  return ok({
    rootId: raw.rootId,
    scopeNotice,
    truncated: Boolean(raw.truncated),
    nodes,
    edges,
  })
}

export interface FetchCausalWaterfallArgs {
  readonly keeper: string
  readonly turnRef: string
  readonly maxDepth?: number
  readonly maxNodes?: number
}

export async function fetchCausalWaterfallRelay(
  args: FetchCausalWaterfallArgs,
  signal?: AbortSignal,
): Promise<Result<CausalWaterfallData, ApiError>> {
  const res = await fetchRelaySnapshot<KeeperCausalWaterfallRelayQuery>(
    keeperCausalWaterfallRelayQuery,
    {
      keeper: args.keeper,
      turnRef: args.turnRef,
      maxDepth: args.maxDepth ?? DEFAULT_CAUSAL_MAX_DEPTH,
      maxNodes: args.maxNodes ?? DEFAULT_CAUSAL_MAX_NODES,
    },
    { signal, noStore: true, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
  )
  if (!res.ok) return res
  return decodeCausalWaterfallResult(res.value)
}
