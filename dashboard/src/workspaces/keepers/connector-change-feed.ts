import { useLayoutEffect, useMemo, useRef, useState } from 'react'
import { isOperatorKeeper } from './keeper-access'
import { connectionAccountScope } from './connector-timeline-scope'
import { calendarDay, normalizeActivity, type TimelineChange, type TimelineSource } from './connector-timeline-model'
import { changeLabels, observeChanges, type Agreement, type Change, type EndReason, type Observation } from './connector-change-stream'

export const changeWindow = 50
type Service = { readonly keeper: string; readonly provider: string; readonly label: string }
export type ChangeFeed = Service & {
  readonly key: string
  readonly account: string
  readonly run: number
  readonly requested: number
  readonly agreed?: Agreement
  readonly ending?: EndReason
  readonly rows: readonly TimelineChange[]
}

export function serviceKey({ keeper, provider }: Pick<Service, 'keeper' | 'provider'>) {
  return JSON.stringify([keeper, provider])
}

function changeRow(feed: ChangeFeed, item: Change): TimelineChange {
  const { keeper, provider, label, account } = feed
  const instant = new Date(item.at * 1000)
  const operation = changeLabels[item.kind] + (item.slot === undefined ? '' : ' #' + (item.slot + 1))
  return {
    flow: 'change', id: 'mcp-change:' + feed.run + ':' + item.seq,
    connection: { providerId: provider, providerLabel: label },
    keeper, operation, ts: item.at, instant, day: calendarDay(instant), outcome: 'observed', seq: item.seq,
    scopes: [connectionAccountScope(keeper, provider, account)],
    search: normalizeActivity([provider, label, keeper, account, operation, item.kind, 'MCP 변경 알림'].join(' ')),
  }
}

export type ConnectorChanges = ReturnType<typeof useConnectorChanges>

// Owned by the same keyed timeline as private calls. An unrelated roster
// update keeps other streams intact. A removed or disabled service loses
// both its live request and its in-memory history before the next paint.
export function useConnectorChanges(sources: readonly TimelineSource[], personal: boolean) {
  const choices = useMemo(() => {
    const entries = new Map<string, Service>()
    if (!personal) for (const source of sources) {
      if (!isOperatorKeeper(source.ownership)) continue
      for (const { providerId: provider, providerLabel: label, state } of source.connections) {
        if (state.kind !== 'on') continue
        const service = { keeper: source.name, provider, label }
        entries.set(serviceKey(service), service)
      }
    }
    return entries
  }, [sources, personal])
  const [history, setHistory] = useState<readonly ChangeFeed[]>([])
  const [active] = useState(() => new Map<string, AbortController>())
  const serial = useRef(0)
  const feeds = useMemo(() => history.filter(feed => choices.has(serviceKey(feed))), [history, choices])
  const rows = useMemo(() => feeds.flatMap(feed => feed.rows), [feeds])

  function abort(key: string) {
    const controller = active.get(key)
    active.delete(key)
    controller?.abort()
  }
  useLayoutEffect(() => {
    if (feeds.length === history.length) return
    for (const feed of history) if (!choices.has(serviceKey(feed))) abort(feed.key)
    setHistory(current => current.filter(feed => choices.has(serviceKey(feed))))
  }, [history, feeds, choices])
  useLayoutEffect(() => () => {
    for (const controller of active.values()) controller.abort()
    active.clear()
  }, [active])

  function stop(key: string) {
    abort(key)
    setHistory(current => current.map(feed => feed.key === key ? { ...feed, ending: 'stopped' } : feed))
  }
  function remove(key: string) {
    abort(key)
    setHistory(current => current.filter(feed => feed.key !== key))
  }
  function start(selected: Observation) {
    const { keeper, provider, account } = selected
    const service = choices.get(serviceKey(selected))
    const key = JSON.stringify([keeper, provider, account])
    if (!service || active.has(key)) return
    const controller = new AbortController()
    active.set(key, controller)
    const run = ++serial.current
    const feed: ChangeFeed = { ...service, key, account, run, requested: selected.resources.length, rows: [] }
    setHistory(current => [feed, ...current.filter(f => f.key !== key)])
    const update = (next: (previous: ChangeFeed) => ChangeFeed) => {
      if (controller.signal.aborted || active.get(key) !== controller) return
      setHistory(current => current.map(f => f.run === run ? next(f) : f))
    }
    void observeChanges(selected, controller.signal,
      agreed => update(f => ({ ...f, agreed })),
      item => update(f => ({ ...f, rows: [changeRow(f, item), ...f.rows].slice(0, changeWindow) })),
    ).then(ending => {
      update(f => ({ ...f, ending }))
      if (active.get(key) === controller) active.delete(key)
    })
  }
  const live = feeds.filter(feed => feed.agreed && !feed.ending).length
  const opening = feeds.some(feed => !feed.ending && !feed.agreed)
  const alert = feeds.some(feed => feed.ending && !['stopped', 'completed'].includes(feed.ending))
  return { choices, feeds, rows, start, stop, remove, live, opening, alert }
}
