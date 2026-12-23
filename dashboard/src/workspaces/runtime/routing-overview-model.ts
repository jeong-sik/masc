/**
 * Pure view model for the unified Routing Info Table in Runtime -> Lanes.
 *
 * Projects `RuntimeResolvedPayload` and optional `RuntimeProbePayload` into
 * scannable routing rows (system/media, declared failover lanes, exact-output
 * lanes, explicit or broken Keeper assignments) while folding healthy
 * default-routed Keepers into a summary list so large rosters stay compact.
 */

import type { RuntimeProviderAdmission } from '../../api/schemas/runtime-resolved'
import { contextWindowLabel, runtimeIdentityParts, standingTone, type RuntimeStandingTone, type RuntimeStatusTone } from './runtime-info-format'
import { holdsCallsBack, standingShortLabel } from './standing-view'
import {
  resolveRuntimeMediaCapabilities,
  type ExactSlotKind,
  type RuntimeLaneOrder,
  type RuntimeLaneSnapshot,
  type RuntimeMediaCapabilities,
  type RuntimeProbePayload,
  type RuntimeResolution,
  type RuntimeResolvedPayload,
  type RuntimeStanding,
} from './types'

export type RoutingRowKind = 'system' | 'failover_lane' | 'exact_lane' | 'keeper_assignment'
export type RoutingScopeFilter = 'all' | RoutingRowKind

export interface RoutingHopView {
  readonly index: number
  readonly runtimeId: string
  readonly model: string
  readonly provider: string | null
  readonly contextLabel: string | null
  readonly capabilities: RuntimeMediaCapabilities
  readonly exactSlotKind: ExactSlotKind | null
  readonly standing: RuntimeStanding | null
  readonly tone: RuntimeStandingTone
  readonly standingLabel: string
  readonly isEffectiveResponder: boolean
  readonly failoverPromoted: boolean
  readonly probeLatencyMs: number | null
  readonly admissionSummary: string | null
  readonly admissionSaturated: boolean
}

export type RoutingQuickEditTarget =
  | { readonly kind: 'default_route' }
  | { readonly kind: 'spare_lane' }
  | { readonly kind: 'media_overrides' }
  | {
      readonly kind: 'edit_lane'
      readonly laneKind: 'failover' | 'exact_output'
      readonly laneId: string
      readonly candidates: readonly string[]
    }
  | {
      readonly kind: 'assign_keeper'
      readonly keeper: string
      readonly currentTarget: string
    }

export interface RoutingOverviewRow {
  readonly key: string
  readonly kind: RoutingRowKind
  readonly kindLabel: string
  readonly title: string
  readonly subtitle: string | null
  readonly targetId: string | null
  readonly showInAll: boolean
  readonly isDefault: boolean
  readonly isSpare: boolean
  readonly order: RuntimeLaneOrder
  readonly assignedKeepers: readonly string[]
  readonly hops: readonly RoutingHopView[]
  readonly effectiveResponder: RoutingHopView | null
  readonly failoverPromoted: boolean
  readonly healthyCount: number
  readonly totalCount: number
  readonly tone: RuntimeStatusTone
  readonly standingLabel: string
  readonly admissionSummary: string | null
  readonly admissionSaturated: boolean
  readonly isBroken: boolean
  readonly brokenReason: string | null
  readonly quickEdit: RoutingQuickEditTarget | null
}

export interface RoutingOverviewCounts {
  readonly healthyPaths: number
  readonly failoverActiveCount: number
  readonly attentionCount: number
  readonly totalAllRows: number
}

export interface RoutingOverviewModel {
  readonly rows: readonly RoutingOverviewRow[]
  readonly defaultRoutedKeepers: readonly string[]
  readonly exactLanesUnavailableReason: string | null
  readonly counts: RoutingOverviewCounts
}

interface AdmissionInfo {
  readonly summary: string
  readonly saturated: boolean
}

function admissionInfoFor(
  entry: RuntimeProviderAdmission['admission'] | undefined,
): AdmissionInfo | null {
  if (entry === undefined) return null
  const active = entry.snapshot?.active ?? 0
  const queueLength = entry.snapshot?.queue_length ?? 0
  const visible = entry.enforced_for_runtime || (entry.snapshot !== null && (active > 0 || queueLength > 0))
  if (!visible) return null
  if (entry.snapshot !== null) {
    const saturated = entry.snapshot.available === 0 || queueLength > 0
    const base = `슬롯 ${entry.snapshot.active}/${entry.snapshot.max_slots}`
    const summary = queueLength > 0 ? `${base} · 대기 ${queueLength}` : base
    return { summary, saturated }
  }
  if (entry.enforced_for_runtime && entry.declared_max !== null) {
    return { summary: `한도 ${entry.declared_max}`, saturated: false }
  }
  return null
}

function isHopHealthy(rt: RuntimeResolution | undefined): boolean {
  return rt !== undefined && !holdsCallsBack(rt.standing)
}

interface BuiltChain {
  readonly hops: readonly RoutingHopView[]
  readonly effectiveResponder: RoutingHopView | null
  readonly failoverPromoted: boolean
  readonly healthyCount: number
  readonly totalCount: number
  readonly tone: RuntimeStatusTone
  readonly standingLabel: string
  readonly admissionSummary: string | null
  readonly admissionSaturated: boolean
}

function buildChain(
  runtimeIds: readonly string[],
  order: RuntimeLaneOrder,
  runtimeById: ReadonlyMap<string, RuntimeResolution>,
  probeLatencyById: ReadonlyMap<string, number | null>,
  admissionById: ReadonlyMap<string, AdmissionInfo>,
  opts: { readonly includeExactSlotKind: boolean },
): BuiltChain {
  const totalCount = runtimeIds.length
  if (totalCount === 0) {
    return {
      hops: [],
      effectiveResponder: null,
      failoverPromoted: false,
      healthyCount: 0,
      totalCount: 0,
      tone: 'bad',
      standingLabel: '후보 없음',
      admissionSummary: null,
      admissionSaturated: false,
    }
  }

  let healthyCount = 0
  let firstHealthyIdx = -1
  let hasVerified = false
  let hasBad = false
  let primaryAdmission: AdmissionInfo | null = null

  const draftHops: RoutingHopView[] = []
  for (let idx = 0; idx < runtimeIds.length; idx += 1) {
    const runtimeId = runtimeIds[idx]!
    const rt = runtimeById.get(runtimeId)
    const identity = runtimeIdentityParts(runtimeId, rt)
    const healthy = isHopHealthy(rt)
    if (healthy) {
      healthyCount += 1
      if (firstHealthyIdx === -1) firstHealthyIdx = idx
    }
    if (rt?.standing.state === 'verified') hasVerified = true
    const tone: RuntimeStandingTone = rt === undefined ? 'bad' : standingTone(rt.standing)
    if (tone === 'bad') hasBad = true
    const admission = admissionById.get(runtimeId) ?? null
    if (admission !== null) {
      if (primaryAdmission === null || (admission.saturated && !primaryAdmission.saturated)) {
        primaryAdmission = admission
      }
    }
    draftHops.push({
      index: idx + 1,
      runtimeId,
      model: identity.primaryModel,
      provider: identity.providerLabel,
      contextLabel: contextWindowLabel(rt?.effective_max_context, rt?.max_output_tokens),
      capabilities: resolveRuntimeMediaCapabilities(rt),
      exactSlotKind: opts.includeExactSlotKind ? identity.slotKind : null,
      standing: rt?.standing ?? null,
      tone,
      standingLabel: rt === undefined ? '미등록 런타임' : standingShortLabel(rt.standing),
      isEffectiveResponder: false,
      failoverPromoted: false,
      probeLatencyMs: probeLatencyById.get(runtimeId) ?? null,
      admissionSummary: admission?.summary ?? null,
      admissionSaturated: admission?.saturated ?? false,
    })
  }

  if (order === 'spread_by_keeper') {
    const tone: RuntimeStatusTone =
      healthyCount === 0 ? (hasBad ? 'bad' : 'warn') : (hasVerified ? 'ok' : 'idle')
    const standingLabel =
      healthyCount === 0
        ? (draftHops.find((h) => h.tone === 'bad')?.standingLabel ?? draftHops[0]!.standingLabel)
        : (hasVerified ? '확인됨' : '성공 기록 없음')
    return {
      hops: draftHops,
      effectiveResponder: null,
      failoverPromoted: false,
      healthyCount,
      totalCount,
      tone,
      standingLabel,
      admissionSummary: primaryAdmission?.summary ?? null,
      admissionSaturated: primaryAdmission?.saturated ?? false,
    }
  }

  // Fixed chain: first registered hop not held back; fall back to hop 0 only
  // when every candidate is held back or unregistered.
  const effectiveIdx = firstHealthyIdx !== -1 ? firstHealthyIdx : 0
  const failoverPromoted = firstHealthyIdx > 0
  const hops = draftHops.map((hop, idx) =>
    idx === effectiveIdx
      ? { ...hop, isEffectiveResponder: true, failoverPromoted }
      : hop,
  )
  const effectiveResponder = hops[effectiveIdx]!
  const tone: RuntimeStatusTone = effectiveResponder.tone
  const standingLabel = effectiveResponder.standingLabel
  return {
    hops,
    effectiveResponder,
    failoverPromoted,
    healthyCount,
    totalCount,
    tone,
    standingLabel,
    admissionSummary: effectiveResponder.admissionSummary ?? primaryAdmission?.summary ?? null,
    admissionSaturated: effectiveResponder.admissionSaturated || (primaryAdmission?.saturated ?? false),
  }
}

function emptyTargetChain(label: string): BuiltChain {
  return {
    hops: [],
    effectiveResponder: null,
    failoverPromoted: false,
    healthyCount: 0,
    totalCount: 0,
    tone: 'idle',
    standingLabel: label,
    admissionSummary: null,
    admissionSaturated: false,
  }
}

function resolveTarget(
  targetId: string,
  laneById: ReadonlyMap<string, RuntimeLaneSnapshot>,
  runtimeById: ReadonlyMap<string, RuntimeResolution>,
  probeLatencyById: ReadonlyMap<string, number | null>,
  admissionById: ReadonlyMap<string, AdmissionInfo>,
): { readonly order: RuntimeLaneOrder; readonly chain: BuiltChain } {
  const lane = laneById.get(targetId)
  if (lane !== undefined) {
    return {
      order: lane.order,
      chain: buildChain(lane.runtime_ids, lane.order, runtimeById, probeLatencyById, admissionById, {
        includeExactSlotKind: false,
      }),
    }
  }
  return {
    order: 'fixed',
    chain: buildChain([targetId], 'fixed', runtimeById, probeLatencyById, admissionById, {
      includeExactSlotKind: false,
    }),
  }
}

function canonicalPathKey(
  row: RoutingOverviewRow,
  declaredLaneIds: ReadonlySet<string>,
): string {
  if (row.kind === 'exact_lane') return `exact:${row.targetId ?? row.key}`
  if (row.kind === 'failover_lane') return `lane:${row.targetId ?? row.key}`
  if (row.targetId === null) return row.key
  if (declaredLaneIds.has(row.targetId)) return `lane:${row.targetId}`
  return `target:${row.targetId}`
}

function buildRowCounts(
  rows: readonly RoutingOverviewRow[],
  declaredLaneIds: ReadonlySet<string>,
): RoutingOverviewCounts {
  const allRows = rows.filter((row) => row.showInAll)
  const healthyKeys = new Set<string>()
  const failoverKeys = new Set<string>()
  const attentionKeys = new Set<string>()
  for (const row of allRows) {
    const pathKey = canonicalPathKey(row, declaredLaneIds)
    if (row.totalCount > 0 && row.healthyCount > 0) healthyKeys.add(pathKey)
    if (row.failoverPromoted) failoverKeys.add(pathKey)
    if (row.isBroken) {
      attentionKeys.add(row.key)
    } else if (row.tone === 'bad' || row.tone === 'warn' || (row.targetId !== null && row.totalCount === 0)) {
      attentionKeys.add(pathKey)
    }
  }
  return {
    healthyPaths: healthyKeys.size,
    failoverActiveCount: failoverKeys.size,
    attentionCount: attentionKeys.size,
    totalAllRows: allRows.length,
  }
}

export function buildRoutingOverviewModel(
  resolved: RuntimeResolvedPayload | null,
  probe: RuntimeProbePayload | null,
): RoutingOverviewModel {
  if (resolved === null) {
    return {
      rows: [],
      defaultRoutedKeepers: [],
      exactLanesUnavailableReason: null,
      counts: { healthyPaths: 0, failoverActiveCount: 0, attentionCount: 0, totalAllRows: 0 },
    }
  }

  const runtimeById = new Map(resolved.runtimes.map((rt) => [rt.id, rt]))
  const laneById = new Map(resolved.lanes.map((lane) => [lane.id, lane]))
  const probeLatencyById = new Map<string, number | null>(
    (probe?.probe.providers ?? []).map((row) => [row.runtime_id, row.latency_ms]),
  )
  const admissionById = new Map<string, AdmissionInfo>()
  for (const item of resolved.provider_admission ?? []) {
    const info = admissionInfoFor(item.admission)
    if (info !== null) admissionById.set(item.runtime_id, info)
  }

  const assignedKeepersByLaneId = new Map<string, string[]>()
  for (const assignment of resolved.assignments) {
    if (assignment.resolved.kind === 'lane' && assignment.resolved.id !== null) {
      const list = assignedKeepersByLaneId.get(assignment.resolved.id)
      if (list) list.push(assignment.keeper)
      else assignedKeepersByLaneId.set(assignment.resolved.id, [assignment.keeper])
    }
  }
  for (const list of assignedKeepersByLaneId.values()) {
    list.sort((a, b) => a.localeCompare(b))
  }

  const rows: RoutingOverviewRow[] = []

  // 1. System & media override rows
  const defaultRoute = resolved.default_route?.trim() || null
  {
    const target = defaultRoute === null
      ? { order: 'fixed' as const, chain: emptyTargetChain('미설정') }
      : resolveTarget(defaultRoute, laneById, runtimeById, probeLatencyById, admissionById)
    rows.push({
      key: 'system:default',
      kind: 'system',
      kindLabel: '시스템',
      title: '기본 라우트',
      subtitle: defaultRoute,
      targetId: defaultRoute,
      showInAll: defaultRoute !== null,
      isDefault: true,
      isSpare: false,
      order: target.order,
      assignedKeepers: defaultRoute !== null ? (assignedKeepersByLaneId.get(defaultRoute) ?? []) : [],
      ...target.chain,
      isBroken: false,
      brokenReason: null,
      quickEdit: { kind: 'default_route' },
    })
  }

  const spareLane = resolved.spare_lane?.trim() || null
  {
    const target = spareLane === null
      ? { order: 'fixed' as const, chain: emptyTargetChain('미설정') }
      : resolveTarget(spareLane, laneById, runtimeById, probeLatencyById, admissionById)
    rows.push({
      key: 'system:spare',
      kind: 'system',
      kindLabel: '시스템',
      title: '예비 레인',
      subtitle: spareLane,
      targetId: spareLane,
      showInAll: spareLane !== null,
      isDefault: false,
      isSpare: true,
      order: target.order,
      assignedKeepers: spareLane !== null ? (assignedKeepersByLaneId.get(spareLane) ?? []) : [],
      ...target.chain,
      isBroken: false,
      brokenReason: null,
      quickEdit: { kind: 'spare_lane' },
    })
  }

  const visionOverride = resolved.media?.vision_reader?.trim() || null
  {
    const target = visionOverride === null
      ? { order: 'fixed' as const, chain: emptyTargetChain('자동 (Keeper 기본)') }
      : resolveTarget(visionOverride, laneById, runtimeById, probeLatencyById, admissionById)
    rows.push({
      key: 'system:media:vision',
      kind: 'system',
      kindLabel: '미디어',
      title: 'Vision 읽기',
      subtitle: visionOverride,
      targetId: visionOverride,
      showInAll: visionOverride !== null,
      isDefault: false,
      isSpare: false,
      order: target.order,
      assignedKeepers: [],
      ...target.chain,
      isBroken: false,
      brokenReason: null,
      quickEdit: { kind: 'media_overrides' },
    })
  }

  const imageOverride = resolved.media?.image_generator?.trim() || null
  {
    const target = imageOverride === null
      ? { order: 'fixed' as const, chain: emptyTargetChain('자동 (Keeper 기본)') }
      : resolveTarget(imageOverride, laneById, runtimeById, probeLatencyById, admissionById)
    rows.push({
      key: 'system:media:image',
      kind: 'system',
      kindLabel: '미디어',
      title: '이미지 생성',
      subtitle: imageOverride,
      targetId: imageOverride,
      showInAll: imageOverride !== null,
      isDefault: false,
      isSpare: false,
      order: target.order,
      assignedKeepers: [],
      ...target.chain,
      isBroken: false,
      brokenReason: null,
      quickEdit: { kind: 'media_overrides' },
    })
  }

  // 2. Declared Failover lanes
  const declaredLanes = resolved.lanes
    .filter((lane) => lane.declared)
    .sort((a, b) => {
      const aDef = a.id === defaultRoute ? 0 : a.id === spareLane ? 1 : 2
      const bDef = b.id === defaultRoute ? 0 : b.id === spareLane ? 1 : 2
      if (aDef !== bDef) return aDef - bDef
      return a.id.localeCompare(b.id)
    })

  for (const lane of declaredLanes) {
    const chain = buildChain(lane.runtime_ids, lane.order, runtimeById, probeLatencyById, admissionById, {
      includeExactSlotKind: false,
    })
    rows.push({
      key: `failover:${lane.id}`,
      kind: 'failover_lane',
      kindLabel: '페일오버 레인',
      title: lane.id,
      subtitle: lane.order === 'spread_by_keeper' ? 'Keeper별 분산' : '고정 순서',
      targetId: lane.id,
      showInAll: true,
      isDefault: lane.id === defaultRoute,
      isSpare: lane.id === spareLane,
      order: lane.order,
      assignedKeepers: assignedKeepersByLaneId.get(lane.id) ?? [],
      ...chain,
      isBroken: lane.runtime_ids.length === 0,
      brokenReason: lane.runtime_ids.length === 0 ? '후보 없음' : null,
      quickEdit: {
        kind: 'edit_lane',
        laneKind: 'failover',
        laneId: lane.id,
        candidates: lane.runtime_ids,
      },
    })
  }

  // 3. Exact Output lanes
  let exactLanesUnavailableReason: string | null = null
  switch (resolved.exact_lanes.state) {
    case 'read': {
      const exactLanes = [...resolved.exact_lanes.lanes].sort((a, b) => a.id.localeCompare(b.id))
      for (const lane of exactLanes) {
        const chain = buildChain(lane.runtime_ids, 'fixed', runtimeById, probeLatencyById, admissionById, {
          includeExactSlotKind: true,
        })
        rows.push({
          key: `exact:${lane.id}`,
          kind: 'exact_lane',
          kindLabel: 'Exact 레인',
          title: lane.id,
          subtitle: '슬롯 고정 순서',
          targetId: lane.id,
          showInAll: true,
          isDefault: false,
          isSpare: false,
          order: 'fixed',
          assignedKeepers: [],
          ...chain,
          isBroken: lane.runtime_ids.length === 0,
          brokenReason: lane.runtime_ids.length === 0 ? '허용된 슬롯 없음' : null,
          quickEdit: {
            kind: 'edit_lane',
            laneKind: 'exact_output',
            laneId: lane.id,
            candidates: lane.runtime_ids,
          },
        })
      }
      break
    }
    case 'unavailable':
      exactLanesUnavailableReason = resolved.exact_lanes.reason
      break
    default: {
      const unreachable: never = resolved.exact_lanes
      return unreachable
    }
  }

  // 4. Individual Keeper assignments (explicit + broken) & folded healthy defaults
  const defaultRoutedKeepers: string[] = []
  const keeperRows: RoutingOverviewRow[] = []

  for (const assignment of resolved.assignments) {
    const res = assignment.resolved
    switch (res.kind) {
      case 'missing': {
        keeperRows.push({
          key: `keeper:${assignment.keeper}`,
          kind: 'keeper_assignment',
          kindLabel: 'Keeper 배정',
          title: assignment.keeper,
          subtitle: assignment.assignment_source === 'explicit' ? '명시 배정 · 누락' : '기본 배정 · 누락',
          targetId: res.id,
          showInAll: true,
          isDefault: false,
          isSpare: false,
          order: 'fixed',
          assignedKeepers: [assignment.keeper],
          hops: [],
          effectiveResponder: null,
          failoverPromoted: false,
          healthyCount: 0,
          totalCount: 0,
          tone: 'bad',
          standingLabel: '배정 누락',
          admissionSummary: null,
          admissionSaturated: false,
          isBroken: true,
          brokenReason: '배정 대상 없음',
          quickEdit: {
            kind: 'assign_keeper',
            keeper: assignment.keeper,
            currentTarget: res.id ?? '',
          },
        })
        break
      }
      case 'unavailable': {
        const target = resolveTarget(res.id, laneById, runtimeById, probeLatencyById, admissionById)
        const reasonText = res.reason.message.trim() || res.reason.kind.trim() || '사용 불가'
        keeperRows.push({
          key: `keeper:${assignment.keeper}`,
          kind: 'keeper_assignment',
          kindLabel: 'Keeper 배정',
          title: assignment.keeper,
          subtitle: `${res.id} (${res.reason.provider_label || res.reason.provider_id})`,
          targetId: res.id,
          showInAll: true,
          isDefault: false,
          isSpare: false,
          order: target.order,
          assignedKeepers: [assignment.keeper],
          ...target.chain,
          tone: 'bad',
          standingLabel: '사용 불가',
          isBroken: true,
          brokenReason: reasonText,
          quickEdit: {
            kind: 'assign_keeper',
            keeper: assignment.keeper,
            currentTarget: res.id,
          },
        })
        break
      }
      case 'lane': {
        if (res.id === null) {
          keeperRows.push({
            key: `keeper:${assignment.keeper}`,
            kind: 'keeper_assignment',
            kindLabel: 'Keeper 배정',
            title: assignment.keeper,
            subtitle: assignment.assignment_source === 'explicit' ? '명시 배정 · 누락' : '기본 배정 · 누락',
            targetId: null,
            showInAll: true,
            isDefault: false,
            isSpare: false,
            order: 'fixed',
            assignedKeepers: [assignment.keeper],
            hops: [],
            effectiveResponder: null,
            failoverPromoted: false,
            healthyCount: 0,
            totalCount: 0,
            tone: 'bad',
            standingLabel: '배정 누락',
            admissionSummary: null,
            admissionSaturated: false,
            isBroken: true,
            brokenReason: '배정 대상 없음',
            quickEdit: {
              kind: 'assign_keeper',
              keeper: assignment.keeper,
              currentTarget: '',
            },
          })
        } else if (assignment.assignment_source === 'explicit') {
          const target = resolveTarget(res.id, laneById, runtimeById, probeLatencyById, admissionById)
          keeperRows.push({
            key: `keeper:${assignment.keeper}`,
            kind: 'keeper_assignment',
            kindLabel: 'Keeper 배정',
            title: assignment.keeper,
            subtitle: `명시 → ${res.id}`,
            targetId: res.id,
            showInAll: true,
            isDefault: false,
            isSpare: false,
            order: target.order,
            assignedKeepers: [assignment.keeper],
            ...target.chain,
            isBroken: false,
            brokenReason: null,
            quickEdit: {
              kind: 'assign_keeper',
              keeper: assignment.keeper,
              currentTarget: res.id,
            },
          })
        } else {
          defaultRoutedKeepers.push(assignment.keeper)
        }
        break
      }
      default: {
        const unreachable: never = res
        return unreachable
      }
    }
  }

  keeperRows.sort((a, b) => {
    if (a.isBroken !== b.isBroken) return a.isBroken ? -1 : 1
    return a.title.localeCompare(b.title)
  })
  defaultRoutedKeepers.sort((a, b) => a.localeCompare(b))
  rows.push(...keeperRows)

  const declaredLaneIds = new Set(declaredLanes.map((lane) => lane.id))

  return {
    rows,
    defaultRoutedKeepers,
    exactLanesUnavailableReason,
    counts: buildRowCounts(rows, declaredLaneIds),
  }
}

export function filterRoutingRows(
  model: RoutingOverviewModel,
  scopeFilter: RoutingScopeFilter,
  searchQuery: string,
): readonly RoutingOverviewRow[] {
  const needle = searchQuery.trim().toLowerCase()
  return model.rows.filter((row) => {
    const scopeMatch = scopeFilter === 'all' ? row.showInAll : row.kind === scopeFilter
    if (!scopeMatch) return false
    if (needle === '') return true
    if (row.title.toLowerCase().includes(needle)) return true
    if (row.kindLabel.toLowerCase().includes(needle)) return true
    if (row.subtitle !== null && row.subtitle.toLowerCase().includes(needle)) return true
    if (row.targetId !== null && row.targetId.toLowerCase().includes(needle)) return true
    if (row.brokenReason !== null && row.brokenReason.toLowerCase().includes(needle)) return true
    if (row.assignedKeepers.some((keeper) => keeper.toLowerCase().includes(needle))) return true
    return row.hops.some(
      (hop) =>
        hop.runtimeId.toLowerCase().includes(needle)
        || hop.model.toLowerCase().includes(needle)
        || (hop.provider !== null && hop.provider.toLowerCase().includes(needle))
        || hop.standingLabel.toLowerCase().includes(needle),
    )
  })
}
