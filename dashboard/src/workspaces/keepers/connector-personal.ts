import { useCallback, useEffect, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { useFollowedReads } from '../../core/followed-reads'
import { apiGet } from '../../core/transport'
import { isRecord } from '../../lib/type-guards'
import { workScopes } from './connector-timeline-scope'
import { callWindowParams, NOT_KEPT, readCallWindow, type CallRange } from './connector-call-window'
import { connectorTemplate } from './connector-results'
import { matchedService, calendarDay, normalizeActivity, type TimelineSource, type TimelineCallSummary } from './connector-timeline-model'
import type { KeeperCalls } from './connector-timeline-read'
import { readPersonalConnections } from './keeper-identity-connections'
import { fetchPersonalKeepersApi, PERSONAL_KEEPERS_READS } from './personal-keepers-wire'

interface PersonalRoster {
  readonly names: ReadonlyMap<string, string>
  readonly sources: readonly TimelineSource[]
  readonly connectionFailure: boolean
}

export function usePersonalRoster(accountId: string) {
  const [read, setRead] = useState<PersonalRoster | 'loading' | 'failed'>('loading')
  const [version, setVersion] = useState(0)
  const retry = useCallback(() => setVersion(v => v + 1), [])
  useFollowedReads(PERSONAL_KEEPERS_READS, retry)
  useEffect(() => {
    const epoch = currentSessionEpoch()
    const controller = new AbortController()
    const { signal } = controller
    const current = () => !signal.aborted && isEpochCurrent(epoch)
    async function load() {
      const res = await fetchPersonalKeepersApi(signal)
      if (!current()) return
      if (!res.ok) { setRead('failed'); return }
      const names = new Map(res.value.map(k => [k.engine_name, k.keeper_id]))
      const services = await readPersonalConnections([...names.keys()], signal).catch(() => null)
      if (!current()) return
      const sources: TimelineSource[] = []
      for (const name of names.keys()) {
        const connections = services?.get(name)
        if (connections?.length) sources.push({ name, ownership: { kind: 'person', ownerAccountId: accountId }, connections })
      }
      setRead({ names, sources, connectionFailure: !services })
    }
    void load().catch(() => { if (current()) setRead('failed') })
    return () => { controller.abort() }
  }, [accountId, version])
  return { read, retry }
}

function invalid(): never { throw new Error('개인 도구 기록의 형식이 올바르지 않습니다.') }

export async function readPersonalCalls(
  source: TimelineSource, limit: number, signal: AbortSignal, period?: CallRange,
): Promise<KeeperCalls> {
  const { name } = source
  const params = new URLSearchParams({ keeper: name, limit: String(limit), ...callWindowParams(name, period) })
  const response = await apiGet<unknown>('/api/v1/external-activity/mine/calls?' + params, {
    signal, ...(period?.kind && { cache: 'no-store' as const }),
  })
  if (!response.ok) return { name, rows: [], failed: true }
  const body = response.value
  if (!isRecord(body) || body.keeper !== name || body.schema !== 'masc.personal_tool_activity.v1'
    || !Array.isArray(body.entries) || typeof body.scanned !== 'number' || !Number.isInteger(body.scanned)
    || body.scanned < body.entries.length || body.scanned > limit) return invalid()
  // 'stale' reports only the age of the newest row; rows the log lost arrive as 'coverage_gap'.
  const lost = body.health === 'coverage_gap'
  if (!lost && body.health !== 'ok' && body.health !== 'empty' && body.health !== 'stale') return invalid()
  const rows: TimelineCallSummary[] = []
  const occurrences = new Map<string, number>()
  let from = Infinity
  for (const value of body.entries) {
    if (!isRecord(value)) return invalid()
    const { ts, tool, duration_ms, outcome, task_id } = value
    const scopes = workScopes(typeof task_id === 'string' ? task_id : null)
    if (typeof ts !== 'number' || !Number.isFinite(ts) || typeof tool !== 'string'
      || (duration_ms !== null && (typeof duration_ms !== 'number' || !Number.isFinite(duration_ms)))
      || (outcome !== 'succeeded' && outcome !== 'failed' && outcome !== 'deferred'
        && outcome !== 'unsettled' && outcome !== 'malformed')) return invalid()
    if ((period?.kind === 'failures' && outcome !== 'failed')
      || ((period?.kind === 'failures' || period?.kind === 'calls') && (ts < period.from || ts >= period.until))) return invalid()
    from = Math.min(from, ts)
    // Two reads can hold the same call. Only calls that look alike need a number.
    const key = JSON.stringify(['summary', name, tool, ts])
    const occurrence = occurrences.get(key) ?? 0
    occurrences.set(key, occurrence + 1)
    const connection = matchedService(source, tool)
    if (!connection) continue
    const remote = tool.slice(connection.providerId.length + 1)
    if (!remote.trim()) continue
    const template = connectorTemplate(tool)
    const operation = template?.service === connection.providerId ? template.operation : remote
    const date = new Date(ts * 1000)
    const instant = ts > 0 && Number.isFinite(date.getTime()) ? date : null
    rows.push({
      summary: true, flow: 'tool', id: `${key}:${occurrence}`,
      entry: { keeper: name, ts, tool, duration_ms }, source, connection, operation, outcome, instant,
      operationKey: template?.service === connection.providerId ? tool : undefined,
      day: instant ? calendarDay(instant) : '', scopes,
      search: normalizeActivity([name, tool, operation, connection.providerLabel, ...scopes.map(scope => scope.label)].join(' ')),
    })
  }
  const window = readCallWindow(body.window, period)
  if (period?.kind === 'failures' && rows.length !== body.scanned) return invalid()
  const keptFrom = window?.partial ? window.ledgerFrom : undefined
  return { name, rows, lost, warning: lost ? '기록 공백' : window?.partial ? NOT_KEPT : undefined, keptFrom, from: Number.isFinite(from) ? from : undefined, full: window ? window.truncated : body.scanned === limit, clockReversed: window?.clockReversed }
}
