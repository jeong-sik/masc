/**
 * What the Quotas screen answers first, computed from the reads it already
 * holds (RFC runtime-and-infra-screens-lead-with-counts-and-spend D4): how
 * many runtimes can answer, how much each limiting window has left, and how
 * many requests run now. The tokens part is quotas-tokens-model.ts. The
 * clock is an argument, so every function here is pure.
 */

import type { ProviderAdmissionPool } from '../../api/schemas/runtime-resolved'
import { utilizationToPct } from './quota-scope-view'
import { runtimeLivenessBlock } from './runtime-liveness'
import {
  formatCreditBalance,
  formatUsd,
  isWindowResetElapsed,
  type ProviderCredentialSource,
  type ProviderUsageScope,
  type ProviderUsageWindow,
  type ProviderUsageWindowKind,
  type RuntimeAssignment,
  type RuntimeLaneSnapshot,
  type RuntimeResolution,
} from './types'

// ── 지금 쓸 수 있는 런타임 ──

/** Whether a runtime can answer now, and if not, the first reason in this
 *  order: no key, a refused key, a quota rest in force, a live rate limit. */
export type RuntimeStanding = 'usable' | 'resting' | 'rate_limited' | 'credential_refused' | 'no_key'

/** The order the summary bar lays its segments in. */
export const RUNTIME_STANDINGS: readonly RuntimeStanding[] = [
  'usable',
  'resting',
  'rate_limited',
  'credential_refused',
  'no_key',
]

export function runtimeStanding(rt: RuntimeResolution, nowUnix: number): RuntimeStanding {
  switch (rt.credential_state) {
    case 'missing':
    case 'unconfigured':
      return 'no_key'
    case 'configured':
    case 'not_required':
    case 'client_managed':
    case 'person_scoped':
    case undefined:
      break
  }
  const block = runtimeLivenessBlock(rt, nowUnix)
  if (block?.kind === 'credential_refused') return 'credential_refused'
  // A rest whose end has passed on this page's clock is over; the next read
  // drops it.
  if (rt.quota_rest !== null && rt.quota_rest.until > nowUnix) return 'resting'
  if (block?.kind === 'rate_limited') return 'rate_limited'
  return 'usable'
}

export interface StandingSegment {
  readonly standing: RuntimeStanding
  readonly runtimeIds: readonly string[]
}

/** One population of runtimes split by standing. Every standing has a
 *  segment, empty ones included, in {@link RUNTIME_STANDINGS} order. */
export interface StandingSplit {
  readonly total: number
  readonly segments: readonly StandingSegment[]
}

export function splitStandings(runtimes: readonly RuntimeResolution[], nowUnix: number): StandingSplit {
  const ids: Record<RuntimeStanding, string[]> = {
    usable: [],
    resting: [],
    rate_limited: [],
    credential_refused: [],
    no_key: [],
  }
  for (const rt of runtimes) ids[runtimeStanding(rt, nowUnix)].push(rt.id)
  return {
    total: runtimes.length,
    segments: RUNTIME_STANDINGS.map((standing) => ({
      standing,
      runtimeIds: [...ids[standing]].sort(),
    })),
  }
}

export function standingCount(split: StandingSplit, standing: RuntimeStanding): number {
  return split.segments.find((segment) => segment.standing === standing)?.runtimeIds.length ?? 0
}

/** The runtimes some Keeper's lane walks. An assignment to a bare runtime
 *  resolves to a lane that holds it alone, so the lanes cover both. */
export function keeperRuntimeIds(
  lanes: readonly RuntimeLaneSnapshot[],
  assignments: readonly RuntimeAssignment[],
): ReadonlySet<string> {
  const laneRuntimes = new Map(lanes.map((lane) => [lane.id, lane.runtime_ids]))
  const ids = new Set<string>()
  for (const assignment of assignments) {
    const target = assignment.resolved
    switch (target.kind) {
      case 'lane':
        if (target.id === null) break
        for (const id of laneRuntimes.get(target.id) ?? []) ids.add(id)
        break
      case 'missing':
      case 'unavailable':
        break
    }
  }
  return ids
}

// ── 남은 한도 ──

/** A window's length in words: 5시간, 7일, 90분, or the provider's label. */
export function windowLengthLabel(kind: ProviderUsageWindowKind): string {
  switch (kind.kind) {
    case 'five_hour':
      return '5시간'
    case 'seven_day':
      return '7일'
    case 'duration_minutes': {
      const minutes = kind.minutes
      if (minutes > 0 && minutes % 1440 === 0) return `${minutes / 1440}일`
      if (minutes > 0 && minutes % 60 === 0) return `${minutes / 60}시간`
      return `${minutes}분`
    }
    case 'provider_label':
      return kind.label
  }
}

/** A window by its length. Its limit id joins the length only to tell it
 *  apart from another window of the same account and the same length. */
function windowLabel(window: ProviderUsageWindow, accountWindows: readonly ProviderUsageWindow[]): string {
  const length = windowLengthLabel(window.window)
  const sameLength = accountWindows.filter((other) => windowLengthLabel(other.window) === length).length
  return window.limit_id === null || sameLength < 2 ? length : `${length} (${window.limit_id})`
}

/** The kind of credential, without where it lives: the place is in the
 *  account's detail drawer. */
function credentialKindLabel(source: ProviderCredentialSource): string {
  switch (source.kind) {
    case 'env':
      return 'API 키'
    case 'file':
      return 'API 키 파일'
    case 'official_client_home':
      return '로그인'
    case 'provider_row':
      return 'runtime.toml 키'
  }
}

/** Each account's name on the screen: its providers and the kind of its
 *  credential, numbered in response order when two accounts read the same. */
export function accountNames(scopes: readonly ProviderUsageScope[]): ReadonlyMap<string, string> {
  const named = scopes.map((scope) => {
    const providers = scope.providers.map((p) => p.display_name || p.id).join(' · ')
    const kind = credentialKindLabel(scope.credential_source)
    return { id: scope.scope_id, name: providers.length > 0 ? `${providers} · ${kind}` : kind }
  })
  const totals = new Map<string, number>()
  for (const { name } of named) totals.set(name, (totals.get(name) ?? 0) + 1)
  const seen = new Map<string, number>()
  const names = new Map<string, string>()
  for (const { id, name } of named) {
    if ((totals.get(name) ?? 0) < 2) {
      names.set(id, name)
      continue
    }
    const ordinal = (seen.get(name) ?? 0) + 1
    seen.set(name, ordinal)
    names.set(id, `${name} ${ordinal}`)
  }
  return names
}

/** A window that can refuse model calls, as the share it has left. */
export interface LimitBar {
  readonly scopeId: string
  readonly account: string
  readonly window: string
  /** 100 minus the used share, 0 to 100. */
  readonly remainingPct: number
  readonly resetsAt: number | null
}

/** A window that is not drawn as a bar, said in words. */
export interface LimitNote {
  readonly scopeId: string
  readonly account: string
  readonly window: string
  readonly text: string
}

export interface LimitView {
  /** Least left first. */
  readonly bars: readonly LimitBar[]
  readonly notes: readonly LimitNote[]
  /** Accounts with no window to show. */
  readonly silent: readonly { readonly scopeId: string; readonly account: string }[]
}

function pctLabel(pct: number): string {
  return `${Math.round(pct)}%`
}

function roleSuffix(role: ProviderUsageWindow['role']): string {
  switch (role) {
    case 'gates_model_calls':
      return ''
    case 'counts_other_use':
      return ' · 모델 호출은 막지 않아요'
    case 'unclassified_limit':
      return ' · 모델 호출을 막는지 몰라요'
  }
}

function noteText(window: ProviderUsageWindow, nowUnix: number): string {
  const u = window.utilization
  switch (u.unit) {
    case 'fraction':
    case 'percent':
      return isWindowResetElapsed(window, nowUnix)
        ? '리셋 시각이 지났어요 · 새 사용량을 기다려요'
        : `${pctLabel(utilizationToPct(u) ?? 0)} 사용${roleSuffix(window.role)}`
    case 'usd':
      return u.limit !== null ? `${formatUsd(u.value)} / ${formatUsd(u.limit)} 사용` : `${formatUsd(u.value)} 사용`
    case 'credit_balance':
      return `잔액 ${formatCreditBalance(u.remaining, u.total, u.currency)}`
    case 'credit_unlimited':
      return '무제한 크레딧'
    case 'credit_overage':
      return u.in_use ? '추가 크레딧 사용 중' : '추가 크레딧 켜짐'
    case 'credit_retracted':
      return '크레딧 잔액 보고가 철회됐어요'
  }
}

/** The bar of a window that gates model calls and reports a used share whose
 *  reset is still ahead, or null when the window is said in words. */
function limitBarOf(window: ProviderUsageWindow, nowUnix: number): { remainingPct: number } | null {
  if (window.role !== 'gates_model_calls') return null
  const u = window.utilization
  switch (u.unit) {
    case 'fraction':
    case 'percent': {
      // The number from before a passed reset says nothing about now.
      if (isWindowResetElapsed(window, nowUnix)) return null
      const used = utilizationToPct(u)
      return used === null ? null : { remainingPct: 100 - used }
    }
    case 'usd':
    case 'credit_balance':
    case 'credit_unlimited':
    case 'credit_overage':
    case 'credit_retracted':
      return null
  }
}

export function limitView(scopes: readonly ProviderUsageScope[], nowUnix: number): LimitView {
  const names = accountNames(scopes)
  const bars: LimitBar[] = []
  const notes: LimitNote[] = []
  const silent: { scopeId: string; account: string }[] = []
  for (const scope of scopes) {
    const account = names.get(scope.scope_id) ?? scope.scope_id
    if (scope.windows.length === 0) {
      silent.push({ scopeId: scope.scope_id, account })
      continue
    }
    for (const window of scope.windows) {
      const bar = limitBarOf(window, nowUnix)
      if (bar !== null) {
        bars.push({
          scopeId: scope.scope_id,
          account,
          window: windowLabel(window, scope.windows),
          remainingPct: bar.remainingPct,
          resetsAt: window.resets_at,
        })
      } else {
        notes.push({ scopeId: scope.scope_id, account, window: windowLabel(window, scope.windows), text: noteText(window, nowUnix) })
      }
    }
  }
  bars.sort((a, b) =>
    a.remainingPct - b.remainingPct
    || (a.resetsAt ?? Number.POSITIVE_INFINITY) - (b.resetsAt ?? Number.POSITIVE_INFINITY)
    || a.account.localeCompare(b.account))
  return { bars, notes, silent }
}

// ── 지금 도는 요청 ──

export type PoolRow =
  | {
      readonly kind: 'read'
      readonly pool: string
      readonly runtimeIds: readonly string[]
      readonly active: number
      readonly max: number
      readonly queue: number
    }
  /** No scheduler answered for the pool: its counts are unknown, not zero. */
  | { readonly kind: 'unread'; readonly pool: string; readonly runtimeIds: readonly string[] }

export interface PoolView {
  /** Pools with a queue first, then the fullest. Unread pools last. */
  readonly rows: readonly PoolRow[]
  /** The rows to show at once, in the same order: pools running or queueing
   *  a request, and pools no scheduler answered for. */
  readonly busy: readonly PoolRow[]
  /** Pools with nothing running and nothing waiting, in the same order. */
  readonly idle: readonly PoolRow[]
  readonly active: number
  readonly max: number
  readonly queue: number
  readonly unread: number
}

/** A pool that runs nothing and has nothing waiting. A pool no scheduler
 *  answered for is not idle: its counts are unknown. */
function isIdle(row: PoolRow): boolean {
  switch (row.kind) {
    case 'read': return row.active === 0 && row.queue === 0
    case 'unread': return false
  }
}

function poolOrder(a: PoolRow, b: PoolRow): number {
  if (a.kind === 'read' && b.kind === 'read') {
    return b.queue - a.queue || b.active / Math.max(b.max, 1) - a.active / Math.max(a.max, 1)
  }
  if (a.kind === 'read') return -1
  if (b.kind === 'read') return 1
  return 0
}

export function poolView(pools: readonly ProviderAdmissionPool[]): PoolView {
  const rows: PoolRow[] = pools.map((pool) =>
    pool.snapshot === null
      ? { kind: 'unread', pool: pool.pool, runtimeIds: pool.runtime_ids }
      : {
          kind: 'read',
          pool: pool.pool,
          runtimeIds: pool.runtime_ids,
          active: pool.snapshot.active,
          max: pool.snapshot.max_slots,
          queue: pool.snapshot.queue_length,
        })
  // Array.prototype.sort is stable, so equal pools keep the server's order.
  rows.sort(poolOrder)
  let active = 0
  let max = 0
  let queue = 0
  let unread = 0
  for (const row of rows) {
    switch (row.kind) {
      case 'read':
        active += row.active
        max += row.max
        queue += row.queue
        break
      case 'unread':
        unread += 1
        break
    }
  }
  return {
    rows,
    busy: rows.filter((row) => !isIdle(row)),
    idle: rows.filter(isIdle),
    active,
    max,
    queue,
    unread,
  }
}
