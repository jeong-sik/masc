import { useCallback, useEffect, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { apiGet } from '../../core/transport'
import { isRecord } from '../../lib/type-guards'
import { workScopes } from './connector-timeline-scope'
import { connectorTemplate } from './connector-results'
import { matchedService, calendarDay, normalizeActivity, type TimelinePeriod, type TimelineSource, type TimelineCallSummary } from './connector-timeline-model'
import type { KeeperCalls } from './connector-timeline-read'
import { readPersonalConnections } from './keeper-identity-connections'
import { decodePersonalKeeperObserverFrame, fetchPersonalKeepersApi } from './personal-keepers-wire'

interface PersonalRoster {
  readonly names: ReadonlyMap<string, string>
  readonly sources: readonly TimelineSource[]
  readonly connectionFailure: boolean
}

export function usePersonalRoster(accountId: string) {
  const [read, setRead] = useState<PersonalRoster | 'loading' | 'failed'>('loading')
  const [version, setVersion] = useState(0)
  const retry = useCallback(() => setVersion(v => v + 1), [])
  useEffect(() => {
    const epoch = currentSessionEpoch()
    const controller = new AbortController()
    const { signal } = controller
    const current = () => !signal.aborted && isEpochCurrent(epoch)
    let names = new Map<string, string>()
    async function load() {
      const res = await fetchPersonalKeepersApi(signal)
      if (!current()) return
      if (!res.ok) { setRead('failed'); return }
      names = new Map(res.value.map(k => [k.engine_name, k.keeper_id]))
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
    const unsubscribe = subscribeObserverFrames(frame => {
      if (current() && decodePersonalKeeperObserverFrame(frame, names)?.refreshKeepers) retry()
    })
    const resync = subscribeObserverResync(retry)
    const reconnect = subscribeObserverReconnect(retry)
    return () => { controller.abort(); unsubscribe(); resync(); reconnect() }
  }, [accountId, version, retry])
  return { read, retry }
}

function invalid(): never { throw new Error('개인 도구 기록의 형식이 올바르지 않습니다.') }

export async function readPersonalCalls(
  source: TimelineSource, limit: number, signal: AbortSignal, period?: TimelinePeriod,
): Promise<KeeperCalls> {
  const { name } = source
  const params = new URLSearchParams({ keeper: name, limit: String(limit),
    ...(period && { from: String(period.from), until: String(period.until) }) })
  const response = await apiGet<unknown>('/api/v1/external-activity/mine/calls?' + params, { signal })
  if (!response.ok) return { name, rows: [], failed: true }
  const body = response.value
  if (!isRecord(body) || body.keeper !== name || body.schema !== 'masc.personal_tool_activity.v1'
    || !Array.isArray(body.entries) || typeof body.scanned !== 'number' || !Number.isInteger(body.scanned)
    || body.scanned < body.entries.length || body.scanned > limit) return invalid()
  // 'stale' reports only the age of the newest row; rows the log lost arrive as 'coverage_gap'.
  const warning = body.health === 'coverage_gap' ? '기록 공백'
    : body.health === 'ok' || body.health === 'empty' || body.health === 'stale' ? undefined : invalid()
  const rows: TimelineCallSummary[] = []
  for (const [index, value] of body.entries.entries()) {
    if (!isRecord(value)) return invalid()
    const { ts, tool, duration_ms, outcome, task_id } = value
    const scopes = workScopes(typeof task_id === 'string' ? task_id : null)
    if (typeof ts !== 'number' || !Number.isFinite(ts) || typeof tool !== 'string'
      || (duration_ms !== null && (typeof duration_ms !== 'number' || !Number.isFinite(duration_ms)))
      || (outcome !== 'succeeded' && outcome !== 'failed' && outcome !== 'deferred'
        && outcome !== 'unsettled' && outcome !== 'malformed')) return invalid()
    const connection = matchedService(source, tool)
    if (!connection) continue
    const remote = tool.slice(connection.providerId.length + 1)
    if (!remote.trim()) continue
    const template = connectorTemplate(tool)
    const operation = template?.service === connection.providerId ? template.operation : remote
    const date = new Date(ts * 1000)
    const instant = ts > 0 && Number.isFinite(date.getTime()) ? date : null
    rows.push({
      summary: true, flow: 'tool', id: JSON.stringify(['summary', name, tool, ts, index]),
      entry: { keeper: name, ts, tool, duration_ms }, source, connection, operation, outcome, instant,
      operationKey: template?.service === connection.providerId ? tool : undefined,
      day: instant ? calendarDay(instant) : '', scopes,
      search: normalizeActivity([name, tool, operation, connection.providerLabel, ...scopes.map(scope => scope.label)].join(' ')),
    })
  }
  // A server that does not read periods answers its newest calls without a
  // window. Those rows are not the period's.
  const window = isRecord(body.window) && typeof body.window.truncated === 'boolean' ? body.window : null
  if (period && !window) return invalid()
  return { name, rows, warning, full: window ? window.truncated === true : body.scanned === limit }
}
