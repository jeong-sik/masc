import { canAccessAdmin, type AuthSession } from '../../core/auth'
import { recordedToolOutcome, type RecordedToolOutcome } from '../../lib/recorded-tool-outcome'
import { canAccessKeeperPrivateContent } from './keeper-access'
import type { IdentityConnection } from './keeper-identity-connections'
import { connectorTemplate } from './connector-results'
import type { KeeperRosterItem, KeeperToolCallEntry } from './types'

export interface TimelineSource extends Pick<KeeperRosterItem, 'name' | 'ownership'> {
  readonly connections: readonly IdentityConnection[]
}

// The identity marks already attached to the roster are the source of scope.
// The raw tool log additionally needs CanAdmin, including on an owned Keeper.
export function timelineSources(
  roster: readonly Pick<KeeperRosterItem, 'name' | 'ownership' | 'declaration'>[],
  services: ReadonlyMap<string, readonly IdentityConnection[]>, session: AuthSession,
): TimelineSource[] {
  if (!canAccessAdmin(session)) return []
  const result: TimelineSource[] = []
  for (const { name, ownership, declaration } of roster) {
    if (declaration || !canAccessKeeperPrivateContent(ownership, session)) continue
    const connections = services.get(name)
    if (connections?.length) result.push({ name, ownership, connections })
  }
  return result
}

export interface TimelineCall {
  readonly id: string
  readonly entry: KeeperToolCallEntry
  readonly source: TimelineSource
  readonly connection: IdentityConnection
  readonly operation: string
  readonly outcome: RecordedToolOutcome
  readonly instant: Date | null
  readonly day: string
  readonly search: string
}

export function calendarDay(date: Date) {
  return [String(date.getFullYear()).padStart(4, '0'), ...[date.getMonth() + 1, date.getDate()].map(n => String(n).padStart(2, '0'))].join('-')
}

function normalize(text: string) {
  return text.normalize('NFC').toLowerCase().replaceAll(/[\s._-]/g, '')
}

export function connectorCalls(source: TimelineSource, entries: readonly KeeperToolCallEntry[]): TimelineCall[] {
  const rows: TimelineCall[] = []
  // Keeper_identity_tools.model_tool_name is provider_id + '_' + remote_name.
  // A connection without a template still gets its recorded output, never a guessed renderer.
  const providers = [...source.connections].sort((a, b) => b.providerId.length - a.providerId.length)
  entries.forEach((entry, index) => {
    if (entry.keeper !== source.name || entry.record_kind !== 'tool_call') return
    const connection = providers.find(c => c.providerId && entry.tool.startsWith(c.providerId + '_'))
    if (!connection) return
    const remote = entry.tool.slice(connection.providerId.length + 1).trim()
    if (!remote) return
    const template = connectorTemplate(entry.tool)
    const operation = template?.service === connection.providerId ? template.operation : remote
    const time = new Date(entry.ts * 1000)
    const instant = entry.ts > 0 && Number.isFinite(time.getTime()) ? time : null
    const outcome = recordedToolOutcome(entry.disposition === undefined
      ? { wire_outcome: entry.wire_outcome } : { disposition: entry.disposition })
    rows.push({
      id: JSON.stringify([source.name, entry.execution_id, entry.tool, entry.ts, index]),
      entry, source, connection, operation, outcome, instant,
      day: instant ? calendarDay(instant) : '',
      search: normalize([entry.keeper, entry.tool, connection.providerLabel, operation].join(' ')),
    })
  })
  return rows
}

export interface TimelineFilters {
  readonly keepers?: readonly string[]
  readonly services?: readonly string[]
  readonly query?: string
  readonly from?: string
  readonly to?: string
  readonly tool?: string
  readonly outcome?: RecordedToolOutcome
  readonly oldest?: boolean
}

export function newestFirst(a: TimelineCall, b: TimelineCall) {
  if (!a.instant || !b.instant) return Number(!!b.instant) - Number(!!a.instant)
  return b.entry.ts - a.entry.ts
}

// Count all the service choices for the selected Keeper, dates and status.
// The service and operation narrow the results without hiding alternatives.
export function timelineOptions(rows: readonly TimelineCall[], filters: TimelineFilters) {
  const keepers = new Set(filters.keepers)
  const services = new Set(filters.services)
  const singleService = services.size === 1 ? filters.services?.[0] : undefined
  const query = normalize(filters.query ?? '')
  const counts = new Map<string, number>()
  const tools = new Map<string, string>()
  const results: TimelineCall[] = []
  let total = 0
  for (const row of rows) {
    const provider = row.connection.providerId
    if (singleService === provider) tools.set(row.entry.tool, row.operation)
    if (keepers.size && !keepers.has(row.entry.keeper)) continue
    if (filters.outcome && filters.outcome !== row.outcome) continue
    if (filters.from && row.day < filters.from) continue
    if (filters.to && (!row.day || row.day > filters.to)) continue
    if (query && !row.search.includes(query)) continue
    counts.set(provider, (counts.get(provider) ?? 0) + 1)
    total++
    if (services.size && !services.has(provider)) continue
    if (!filters.tool || filters.tool === row.entry.tool) results.push(row)
  }
  const names = new Map<string, number>()
  for (const label of tools.values()) names.set(label, (names.get(label) ?? 0) + 1)
  for (const [id, label] of tools) {
    if (singleService && (names.get(label) ?? 0) > 1) tools.set(id, label + ' · ' + id.slice(singleService.length + 1))
  }
  if (filters.tool && !tools.has(filters.tool)) tools.set(filters.tool, filters.tool)
  results.sort((a, b) => filters.oldest && a.instant && b.instant ? newestFirst(b, a) : newestFirst(a, b))
  return { counts, tools, total, results }
}
