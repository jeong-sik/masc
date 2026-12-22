import { receiptDocumentSearch } from './connector-message-data'
import { accountNameProblem } from '../../lib/oauth-account'
import type { TimelineDecision } from './connector-decision-model'
import { canAccessAdmin, type AuthSession } from '../../core/auth'
import { recordedToolOutcome, type RecordedToolOutcome } from '../../lib/recorded-tool-outcome'
import { canAccessKeeperPrivateContent } from './keeper-access'
import type { IdentityConnection } from './keeper-identity-connections'
import { argumentScopes, callScopes, connectionAccountScope, receiptScopes, type ActivityScope } from './connector-timeline-scope'
import { serviceName } from './connector-model'
import { isSlackPost } from './connector-slack-text'
import { connectorOperation, connectorTemplate } from './connector-results'
import { ACTIVITY_DETAIL_LABELS, providerAliases, providers, receiptActions, receiptLabel, receiptStatus, type Receipt } from './external-activity'
import type { KeeperRosterItem, KeeperToolCallEntry } from './types'

export interface TimelineSource extends Pick<KeeperRosterItem, 'name' | 'ownership'> {
  readonly connections: readonly IdentityConnection[]
}

// The identity marks already attached to the roster are the source of scope.
// The raw tool log is shown to Admin sessions only, including on an owned Keeper.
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

// The personal summary cannot be passed to the raw result inspector.
export interface TimelineCallSummary extends Omit<TimelineCall, 'entry' | 'summary'> {
  readonly summary: true
  readonly entry: Pick<KeeperToolCallEntry, 'ts' | 'tool' | 'keeper'> & { readonly duration_ms: number | null }
}

export interface TimelineCall {
  readonly summary?: false
  readonly flow: 'tool'
  readonly id: string
  readonly entry: KeeperToolCallEntry
  readonly source: TimelineSource
  readonly connection: IdentityConnection
  readonly operationKey?: string
  readonly operation: string
  readonly outcome: RecordedToolOutcome
  readonly instant: Date | null
  readonly day: string
  readonly scopes: readonly ActivityScope[]
  readonly search: string
}

export { receiptStatus }

export interface TimelineReceipt {
  readonly flow: 'in' | 'out'
  readonly id: string
  readonly receipt: Receipt
  readonly ts: number
  readonly connection: { providerId: string; providerLabel: string }
  readonly operation: string
  readonly outcome: RecordedToolOutcome
  readonly instant: Date
  readonly day: string
  readonly scopes: readonly ActivityScope[]
  readonly search: string
}

// A saved cable with the ends it has now, seen three ways: its last firing,
// the rows it put in Keeper queues that are still there, and the
// deliveries its passage record says it did not make for a fault.
export interface TimelinePatch {
  readonly flow: 'patch'
  readonly id: string
  readonly ts: number
  readonly patchId: string
  readonly patchName: string
  readonly cableId: string
  readonly from: string
  readonly to: string
  readonly status: string
  readonly connection: { providerId: 'patchbay'; providerLabel: 'Patchbay' }
  readonly operation: '마지막 신호' | 'Keeper 큐에 남음' | '전하지 않음'
  readonly outcome: 'signal' | 'pending' | 'attention'
  readonly instant: Date | null
  readonly day: string
  readonly scopes: readonly ActivityScope[]
  readonly search: string
}

export interface TimelineChange {
  readonly flow: 'change'
  readonly id: string
  readonly keeper: string
  readonly connection: Pick<IdentityConnection, 'providerId' | 'providerLabel'>
  readonly operation: string
  readonly outcome: 'observed'
  readonly seq: number
  readonly ts: number
  readonly instant: Date
  readonly day: string
  readonly scopes: readonly ActivityScope[]
  readonly search: string
}

// Keep the canonical request when the display is grouped with its service.
// The original object is the write guard for the current decision snapshot.
type DisplayDecision = TimelineDecision & {
  readonly request?: TimelineDecision
  readonly operationLabel?: string
  readonly operationKey?: string
  readonly toolName?: string
}
export type TimelineRow = TimelineReceipt | TimelineCall | TimelineCallSummary | TimelinePatch | TimelineChange | DisplayDecision
export type TimelineOutcome = TimelineRow['outcome']

export function rowKeeper(row: TimelineRow): string | null {
  switch (row.flow) {
    case 'change':
    case 'decision': return row.keeper
    case 'tool': return row.entry.keeper
    case 'in':
    case 'out': return row.receipt.keeper
    case 'patch': return null
  }
}

function operationKey(row: TimelineRow) {
  switch (row.flow) {
    case 'decision': return row.request ? row.operationKey ?? row.operation : null
    case 'tool': return row.operationKey ?? row.entry.tool
    case 'in':
    case 'out': return 'receipt:' + row.receipt.kind
    // Patch signals and deliveries use the status picker. They are not
    // individual operations a Keeper can run.
    case 'change':
    case 'patch': return null
  }
}

function timestamp(row: TimelineRow) {
  switch (row.flow) {
    case 'decision': return row.ts ?? Number.NaN
    case 'tool': return row.entry.ts
    case 'in':
    case 'out':
    case 'change':
    case 'patch': return row.ts
  }
}

export type Flow = TimelineRow['flow']

export function receiptHeadline(receipt: Receipt): string {
  if ((receipt.kind === 'reply' || receipt.kind === 'post') && receipt.uploadsUnreadable) {
    const status = receipt.state === 'confirmed'
      ? receipt.kind === 'post' ? '본문 확인' : '답변 확인'
      : receiptLabel(receipt)
    return status + ' · 첨부 기록을 읽지 못했습니다'
  }
  if ((receipt.kind === 'reply' || receipt.kind === 'post') && receipt.state === 'confirmed' && receipt.uploads) {
    const { unconfirmed, not_sent: notSent } = receipt.uploads.counts
    if (unconfirmed) return '답변 확인 · 첨부 미확인'
    if (notSent) return '답변 확인 · 첨부 누락'
  }
  return receiptLabel(receipt)
}

export function receiptRow(receipt: Receipt): TimelineReceipt {
  const { ts, keeper, kind, service, state, label, http } = receipt
  const providerLabel = providers[service]
  const instant = new Date(ts * 1000)
  const operation = receiptActions[kind]
  const direction = state === 'received' || state === 'rejected' ? 'in' : 'out'
  const event = receipt.kind === 'webhook_in' ? receipt.delivery?.cloudEvent : undefined
  const githubEvent = receipt.kind === 'webhook_in' ? receipt.delivery?.githubEvent : undefined
  const message = service !== 'webhook' && receipt.message?.status === 'shown' ? receipt.message : undefined
  const detailLabel = service === 'webhook' && receipt.detail ? ACTIVITY_DETAIL_LABELS[receipt.detail] : ''
  const evidence = kind === 'reply' || kind === 'post' ? receipt : undefined
  const uploads = evidence?.uploads
  const uncertain = state === 'unconfirmed' || uploads?.counts.unconfirmed
    || (evidence?.uploadsUnreadable && state === 'confirmed')
  const missing = state === 'not_sent' || state === 'rejected' || uploads?.counts.not_sent
  const search = [providerLabel, providerAliases[service], event && 'CloudEvents', event?.type, event?.source,
    githubEvent && 'GitHub', githubEvent, keeper ?? '공용 워크스페이스', label, operation, message?.author,
    message?.writer === 'operator' ? '운영자 operator' : undefined, message?.text,
    ...(message?.files ?? []).map(file => file.name),
    ...(message ? receiptDocumentSearch(message) : []),
    ...(uploads ? ['첨부', receiptHeadline(receipt), ...uploads.groups.flatMap(group =>
      [receiptStatus[group.state], ...(group.state === 'confirmed' ? group.remoteIds ?? [] : [])])] : evidence?.uploadsUnreadable ? [receiptHeadline(receipt)] : []),
    receiptLabel(receipt), detailLabel, direction === 'in' ? '수신 inbound' : '발신 outbound',
    service === 'webhook' ? receipt.installation : receipt.tenantId, http === null ? '' : 'HTTP ' + http]
  return {
    id: 'receipt:' + receipt.id, receipt, ts, flow: direction, instant, day: calendarDay(instant),
    scopes: receiptScopes(receipt),
    connection: { providerId: service, providerLabel }, operation, search: normalizeActivity(search.join(' ')),
    outcome: uncertain ? 'unsettled' : missing ? 'failed' : 'succeeded',
  }
}

// Re-index only the loaded rows. Paging, ownership checks and receipt
// identity always use the server's original first-received order.
export function onEventClock(row: TimelineRow): TimelineRow {
  if (row.flow !== 'in' || row.receipt.kind !== 'webhook_in') return row
  const ts = row.receipt.delivery?.cloudEvent?.occurredAt
  if (ts == null) return row
  const instant = new Date(ts * 1000)
  return { ...row, ts, instant, day: calendarDay(instant) }
}

export function calendarDay(date: Date) {
  return [String(date.getFullYear()).padStart(4, '0'), ...[date.getMonth() + 1, date.getDate()].map(n => String(n).padStart(2, '0'))].join('-')
}

export function normalizeActivity(text: string) {
  return text.normalize('NFC').toLowerCase().replaceAll(/[\s._-]/g, '')
}

export function matchedService(source: Pick<TimelineSource, 'connections'>, tool: string) {
  // A longer provider id wins when names share an underscore boundary.
  return source.connections.reduce<IdentityConnection | undefined>((best, current) =>
    current.providerId && tool.startsWith(current.providerId + '_')
      && (!best || current.providerId.length > best.providerId.length) ? current : best, undefined)
}

function operationTitle(provider: string, remote: string) {
  return isSlackPost(provider, remote) ? '메시지 보내기' : undefined
}

// Pending prompts and recorded calls must use the same operation and
// argument projection. Do not parse preview strings into project selectors.
function toolProjection(provider: string, name: string, remote: string, input: unknown) {
  const selected = connectorOperation(name, typeof input === 'object' ? input : undefined)
  const known = selected?.template.service === provider ? selected : undefined
  const unregistered = !connectorTemplate(name)
  const args = known ? known.input : unregistered ? input : null
  return { known, unregistered, args, operation: known?.template.operation ?? operationTitle(provider, remote) ?? remote }
}

export function groupDecisions(rows: readonly TimelineDecision[], sources: readonly TimelineSource[]): DisplayDecision[] {
  const byKeeper = new Map(sources.map(source => [source.name, source]))
  return rows.map(row => {
    if (row.decision.kind === 'ask') return row
    if (row.decision.kind === 'input') {
      // A live prompt has an explicit owner and provider even for a member
      // who cannot read the admin tool catalog. Never infer it by prefix.
      const { provider, label, keeper, account, tool, arguments: args } = row.decision.item
      const name = provider + '_' + tool
      const projected = toolProjection(provider, name, tool, args)
      const scopes = argumentScopes(provider, projected.args)
      if (!accountNameProblem(account)) scopes.push(connectionAccountScope(keeper, provider, account))
      return { ...row, request: row, connection: { providerId: provider, providerLabel: label },
        operation: projected.operation, operationKey: projected.known?.key ?? name, toolName: name, scopes,
        search: row.search + normalizeActivity([name, projected.operation, projected.known?.method,
          ...scopes.map(scope => scope.label)].join(' ')) }
    }
    const source = byKeeper.get(row.keeper)
    // Gate operations are opaque. Only an explicit, server-projected
    // identity may connect them. Tool approvals already name the model tool.
    const gate = row.decision.kind === 'gate' || row.decision.kind === 'resolved' ? row.decision : null
    const identity = gate?.identity
    const operation = identity ? identity.provider + '_' + identity.name : row.operation
    // A verified Gate record remains readable after disconnection. Its
    // label is display data, never a source of connected tools or access.
    const service = gate
      ? source?.connections.find(connection => connection.providerId === identity?.provider)
      : source && matchedService(source, operation)
    const providerId = identity?.provider ?? service?.providerId
    if (!providerId || !operation.slice(providerId.length + 1).trim()) return row
    const providerLabel = service?.providerLabel
      ?? (Object.hasOwn(serviceName, providerId) ? serviceName[providerId as keyof typeof serviceName] : providerId)
    const alias = Object.hasOwn(providerAliases, providerId)
      ? providerAliases[providerId as keyof typeof providerAliases] : ''
    const action = identity && operationTitle(providerId, identity.name)
    const operationLabel = !service && identity ? providerLabel + ' · ' + (action ?? identity.name) : action
    return { ...row, request: row, operation, operationLabel,
      connection: service ? { providerId, providerLabel } : row.connection,
      search: row.search + normalizeActivity([providerId, providerLabel, alias, operation, operationLabel].join(' ')) }
  })
}

export function connectorCalls(source: TimelineSource, entries: readonly KeeperToolCallEntry[]): TimelineCall[] {
  const rows: TimelineCall[] = []
  // Keeper_identity_tools.model_tool_name is provider_id + '_' + remote_name.
  // A connection without a template still gets its recorded output, never a guessed renderer.
  entries.forEach((entry, index) => {
    if (entry.keeper !== source.name || entry.record_kind !== 'tool_call') return
    const connection = matchedService(source, entry.tool)
    if (!connection) return
    const remote = entry.tool.slice(connection.providerId.length + 1).trim()
    if (!remote) return
    const { known, args, operation, unregistered } = toolProjection(connection.providerId, entry.tool, remote, entry.input)
    const time = new Date(entry.ts * 1000)
    const instant = entry.ts > 0 && Number.isFinite(time.getTime()) ? time : null
    const outcome = recordedToolOutcome(entry.disposition === undefined
      ? { wire_outcome: entry.wire_outcome } : { disposition: entry.disposition })
    const scopes = callScopes(connection.providerId, entry, args)
    rows.push({
      flow: 'tool',
      id: JSON.stringify([source.name, entry.execution_id, entry.tool, entry.ts, index]),
      entry, source, connection, operation, operationKey: known?.key ?? (entry.hasMcpView && entry.execution_id && unregistered
        ? entry.tool : undefined), outcome, instant,
      day: instant ? calendarDay(instant) : '',
      scopes, search: normalizeActivity([entry.keeper, entry.tool, connection.providerLabel, operation, known?.key, known?.method,
        ...scopes.map(s => s.label)].join(' ')),
    })
  })
  return rows
}

export interface TimelineFilters {
  readonly flow?: Flow
  readonly keepers?: readonly string[]
  readonly services?: readonly string[]
  readonly query?: string
  readonly scopes?: readonly string[]
  readonly hour?: number
  readonly recentDays?: 1 | 7 | 30
  readonly from?: string
  readonly to?: string
  readonly tool?: string
  readonly outcome?: TimelineOutcome
  readonly oldest?: boolean
  // Instants in seconds, from inclusive and until exclusive: the period a
  // summary counted. The saved view does not keep it.
  readonly period?: TimelinePeriod
}

export interface TimelinePeriod { readonly from: number; readonly until: number }

export function newestFirst(a: TimelineRow, b: TimelineRow) {
  if (!a.instant || !b.instant) return Number(!!b.instant) - Number(!!a.instant)
  return timestamp(b) - timestamp(a)
}

// Count all the service choices for the selected Keeper, dates and status.
// The service and operation narrow the results without hiding alternatives.
export function timelineOptions<T extends TimelineRow>(rows: readonly T[], filters: TimelineFilters, aliases?: ReadonlyMap<string, string>) {
  const keepers = new Set(filters.keepers)
  const services = new Set(filters.services)
  const singleService = services.size === 1 ? filters.services?.[0] : undefined
  const selectedScopes = new Set(filters.scopes)
  const query = normalizeActivity(filters.query ?? '')
  const counts = new Map<string, number>()
  const latest = new Map<string, TimelineRow>()
  const tools = new Map<string, string>()
  const results: T[] = []
  // The clock is a facet of the current selection. Keep its other hours
  // visible while narrowing the list, including midnight (0).
  const hours = Array<number>(24).fill(0)
  const directions: Record<Flow, number> = { in: 0, out: 0, tool: 0, patch: 0, decision: 0, change: 0 }
  let total = 0
  let hiddenPatches = 0
  for (const row of rows) {
    const provider = row.connection.providerId
    const keeper = rowKeeper(row)
    const operationId = operationKey(row)
    const matchesFlow = !filters.flow || row.flow === filters.flow
    if (operationId !== null && singleService === provider && matchesFlow
      && (row.flow !== 'decision' || row.operationLabel || !tools.has(operationId))) {
      tools.set(operationId, row.flow === 'decision' ? row.operationLabel ?? row.operation : row.operation)
    }
    const excludedByKeeper = keepers.size > 0 && (keeper === null || !keepers.has(keeper))
    if (excludedByKeeper && row.flow !== 'patch') continue
    if (selectedScopes.size && !row.scopes.some(scope => selectedScopes.has(scope.key))) continue
    if (filters.outcome && filters.outcome !== row.outcome) continue
    if (filters.from && row.day < filters.from) continue
    if (filters.to && (!row.day || row.day > filters.to)) continue
    if (filters.period) {
      const at = timestamp(row)
      if (!(at >= filters.period.from && at < filters.period.until)) continue
    }
    if (query && !row.search.includes(query) && !(keeper && normalizeActivity(aliases?.get(keeper) ?? '').includes(query))) continue
    const matchesService = !services.size || services.has(provider)
    const hour = row.instant?.getHours()
    const matchesTool = !filters.tool || filters.tool === operationId
      || (row.flow === 'tool' && row.entry.tool === filters.tool)
      || (row.flow === 'decision' && row.toolName === filters.tool)
    const matchesHour = filters.hour === undefined || hour === filters.hour
    if (excludedByKeeper) {
      // A Keeper at a cable endpoint does not own the patch. Offer to clear
      // this filter only when doing so would actually reveal a matching row.
      if (matchesService && matchesFlow && matchesTool && matchesHour) hiddenPatches++
      continue
    }
    if (hour !== undefined && matchesService && matchesFlow && matchesTool) hours[hour] = hours[hour]! + 1
    if (!matchesHour) continue
    if (matchesService) directions[row.flow]++
    if (!matchesFlow) continue
    counts.set(provider, (counts.get(provider) ?? 0) + 1)
    const previous = latest.get(provider)
    if (!previous || newestFirst(row, previous) < 0) latest.set(provider, row)
    total++
    if (!matchesService) continue
    if (matchesTool) results.push(row)
  }
  const names = new Map<string, number>()
  for (const label of tools.values()) names.set(label, (names.get(label) ?? 0) + 1)
  for (const [id, label] of tools) {
    if (!singleService || (names.get(label) ?? 0) < 2) continue
    // A disconnected operation in the Gate column still has its original
    // service prefix. Drop a prefix only when it matches this column.
    const prefix = singleService + '_'
    tools.set(id, label + ' · ' + (id.startsWith(prefix) ? id.slice(prefix.length) : id))
  }
  if (filters.tool && !tools.has(filters.tool)) {
    const receipt = Object.entries(receiptActions).find(([kind]) => 'receipt:' + kind === filters.tool)
    tools.set(filters.tool, receipt?.[1] ?? connectorTemplate(filters.tool)?.operation ?? filters.tool)
  }
  results.sort((a, b) => filters.oldest && a.instant && b.instant ? newestFirst(b, a) : newestFirst(a, b))
  // Place the services behind the most recent activity within thumb reach,
  // regardless of which Keeper's history completed first.
  const recent = new Map([...counts].sort(([a], [b]) => newestFirst(latest.get(a)!, latest.get(b)!)))
  return { counts: recent, tools, total, results, directions, hours, hiddenPatches }
}
