import { apiGet } from '../core/transport'
import { isCount, isRecord, isStringArray } from '../lib/type-guards'

export const FLEET_SCOPE_NOTICE = '현재 권한 범위 내 협업만 표시'

export type CollaborationKind = 'delegation' | 'patchbay' | 'verification'
type FleetSource = 'turn_records' | 'patchbay_passages'

export interface FleetEdge {
  readonly source: string
  readonly target: string
  readonly kind: CollaborationKind
  readonly weight: number
  readonly last_at: number
}

export interface KeeperFleetEdges {
  readonly window_s: number
  readonly max_edges: number
  readonly scope_notice: typeof FLEET_SCOPE_NOTICE
  readonly truncated: boolean
  readonly degraded_sources: readonly FleetSource[]
  readonly nodes: readonly string[]
  readonly edges: readonly FleetEdge[]
  /** Local deadline derived from the latest HTTP response, never from cached JSON. */
  readonly revalidateAtMs?: number
}

function hasNoUnknownKeys(raw: Record<string, unknown>, keys: readonly string[]): boolean {
  return Object.keys(raw).every((key) => keys.includes(key))
}

function invalid(): never {
  // Never put a rejected payload or a peer identifier in an error surface.
  throw new Error('Keeper 협업 응답 형식을 확인할 수 없습니다.')
}

function isSource(value: unknown): value is FleetSource {
  return value === 'turn_records' || value === 'patchbay_passages'
}

function isEdge(raw: unknown): raw is FleetEdge {
  return isRecord(raw)
    && hasNoUnknownKeys(raw, ['source', 'target', 'kind', 'weight', 'last_at'])
    && typeof raw.source === 'string' && typeof raw.target === 'string'
    && raw.source !== raw.target
    && (raw.kind === 'delegation' || raw.kind === 'patchbay' || raw.kind === 'verification')
    && isCount(raw.weight) && raw.weight > 0
    && typeof raw.last_at === 'number' && Number.isFinite(raw.last_at)
    && raw.last_at >= 0 && Number.isFinite(new Date(raw.last_at * 1000).getTime())
}

export function decodeKeeperFleetEdges(raw: unknown): KeeperFleetEdges {
  if (!isRecord(raw) || !hasNoUnknownKeys(raw, [
    'window_s', 'max_edges', 'scope_notice', 'truncated', 'degraded_sources', 'nodes', 'edges',
  ])) return invalid()
  const { window_s, max_edges, scope_notice, truncated, degraded_sources, nodes, edges } = raw
  if (!isCount(window_s) || window_s < 300 || window_s > 86400
    || !isCount(max_edges) || max_edges < 1 || max_edges > 200
    || scope_notice !== FLEET_SCOPE_NOTICE || typeof truncated !== 'boolean'
    || !Array.isArray(degraded_sources) || degraded_sources.length > 2
    || !degraded_sources.every(isSource) || new Set(degraded_sources).size !== degraded_sources.length
    || !Array.isArray(edges) || edges.length > max_edges || !edges.every(isEdge)
    || !Array.isArray(nodes) || nodes.length > edges.length * 2 || !isStringArray(nodes)) return invalid()

  const names = new Set(nodes)
  // Keeper_id.Keeper_name accepts lowercase portable names with no leading dot.
  if (names.size !== nodes.length || nodes.some(name => !/^[a-z0-9_-][a-z0-9._-]{0,63}$/.test(name))) {
    return invalid()
  }
  const connected = new Set<string>()
  const seen = new Set<string>()
  for (const { source, target, kind } of edges) {
    const key = `${source}:${target}:${kind}`
    if (!names.has(source) || !names.has(target) || seen.has(key)) return invalid()
    seen.add(key)
    connected.add(source)
    connected.add(target)
  }
  if (connected.size !== names.size) return invalid()
  return { window_s, max_edges, scope_notice, truncated, degraded_sources, nodes, edges }
}

export function fetchKeeperFleetEdges(signal: AbortSignal) {
  return apiGet<KeeperFleetEdges>('/api/v1/keepers/fleet-edges', {
    signal,
    decode(raw, status, _instance, headers) {
      if (status !== 200) return invalid()
      const data = decodeKeeperFleetEdges(raw)
      const remaining = headers?.get('x-masc-revalidate-after-ms')
      if (remaining == null) return data
      const ms = Number(remaining)
      if (!data.edges.length || !/^[1-9]\d*$/.test(remaining) || ms > data.window_s * 1000 + 1) {
        return invalid()
      }
      return { ...data, revalidateAtMs: Date.now() + ms }
    },
  })
}
