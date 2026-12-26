/** What the roster shows of one row, and in which order the rows stand. */

import { compareKeeperGroupNames } from '../../lib/keeper-group'
import { contextSeverityTone } from '../../api/keeper-diagnostics'
import { type Observed, observedAbsent, observedValue } from '../../core/resource-cache'
import { keeperHealthLabel } from './keeper-health'
import type { KeeperRosterItem, RosterMode } from './types'

export function observeRosterContextPct(item: KeeperRosterItem): Observed<number> {
  if (typeof item.context_ratio === 'number' && Number.isFinite(item.context_ratio)) {
    return observedValue(Math.max(0, Math.min(100, Math.round(item.context_ratio * 100))))
  }
  if (
    item.context_provenance === 'estimated'
    && typeof item.estimated_context_ratio === 'number'
    && Number.isFinite(item.estimated_context_ratio)
  ) {
    return observedValue(Math.max(0, Math.min(100, Math.round(item.estimated_context_ratio * 100))))
  }
  if (item.context_unavailable_reason) {
    return observedAbsent(item.context_unavailable_reason)
  }
  return observedAbsent()
}

/**
 * The color of a Keeper's context pill: how full the context is, and no color
 * when it was not read. The header and the roster show the same Keeper, so
 * they take the color from here.
 */
export function contextPillTone(context: Observed<number>): 'ok' | 'warn' | 'bad' | undefined {
  if (context.kind !== 'value') return undefined
  const tone = contextSeverityTone(context.data)
  return tone === 'absent' ? undefined : tone
}

export function formatContextDetail(item: Pick<
  KeeperRosterItem,
  'context_ratio' | 'context_tokens' | 'context_max' | 'context_provenance' | 'estimated_context_ratio' | 'context_unavailable_reason'
>): { readonly label: string; readonly tooltip: string; readonly estimated: boolean } {
  if (typeof item.context_ratio === 'number' && Number.isFinite(item.context_ratio)) {
    const pct = Math.max(0, Math.min(100, Math.round(item.context_ratio * 100)))
    const tok = item.context_tokens != null && item.context_max != null
      ? `${item.context_tokens.toLocaleString('en-US')} / ${item.context_max.toLocaleString('en-US')} tok`
      : `측정됨 (${pct}%)`
    return { label: `${pct}%`, tooltip: tok, estimated: false }
  }
  if (
    item.context_provenance === 'estimated'
    && typeof item.estimated_context_ratio === 'number'
    && Number.isFinite(item.estimated_context_ratio)
  ) {
    const pct = Math.max(0, Math.min(100, Math.round(item.estimated_context_ratio * 100)))
    return {
      label: `~${pct}%`,
      tooltip: `추정 컨텍스트 비율 (~${pct}%)${item.context_unavailable_reason ? ` · ${item.context_unavailable_reason}` : ''}`,
      estimated: true,
    }
  }
  const reason = item.context_unavailable_reason
  return {
    label: '없음',
    tooltip: reason ? `컨텍스트 미측정 (${reason})` : '컨텍스트 미측정',
    estimated: false,
  }
}

export function isKeeperPathResting(
  k: Pick<KeeperRosterItem, 'runtime_path_rest' | 'paused' | 'keepalive_running' | 'health' | 'phase'>,
): boolean {
  if (k.runtime_path_rest?.status !== 'resting') return false
  if (k.paused || !k.keepalive_running) return false
  const h = k.health.toLowerCase()
  const p = k.phase.toLowerCase()
  return h !== 'offline' && p !== 'offline' && p !== 'stopped' && p !== 'paused'
}

export function needsRosterAttention(k: KeeperRosterItem): boolean {
  return k.attention.state === 'blocked' || k.boot_refusal != null
}

export function filterAndSortRoster(
  items: readonly KeeperRosterItem[],
  mode: RosterMode,
  query: string,
): readonly KeeperRosterItem[] {
  const q = query.trim().toLowerCase()
  const filtered = q.length === 0
    ? [...items]
    : items.filter((k) =>
        k.name.toLowerCase().includes(q)
        || (k.group?.toLowerCase().includes(q) ?? false)
        || (k.runtime_id?.toLowerCase().includes(q) ?? false)
        || k.health.toLowerCase().includes(q)
        || keeperHealthLabel(k.health).toLowerCase().includes(q)
        || (k.runtime_blocker_summary?.toLowerCase().includes(q) ?? false),
      )

  if (mode === 'attention') {
    const scored = filtered.map((item) => {
      const score = needsRosterAttention(item) ? 0 : isKeeperPathResting(item) ? 1 : item.paused ? 2 : 3
      const ctx = item.context_ratio !== null
        ? item.context_ratio
        : item.context_provenance === 'estimated' && item.estimated_context_ratio != null
          ? item.estimated_context_ratio
          : -1
      return { item, score, ctx }
    })
    scored.sort((a, b) => {
      if (a.score !== b.score) return a.score - b.score
      return b.ctx - a.ctx || a.item.name.localeCompare(b.item.name)
    })
    return scored.map((entry) => entry.item)
  }
  if (mode === 'wall24h') {
    return filtered.sort((a, b) => {
      const diff = (b.turns_24h ?? -1) - (a.turns_24h ?? -1)
      return diff !== 0 ? diff : a.name.localeCompare(b.name)
    })
  }
  return filtered.sort((a, b) => {
    const c = compareKeeperGroupNames(a.group, b.group)
    return c !== 0 ? c : a.name.localeCompare(b.name)
  })
}
