import { currentSessionEpoch } from '../../core/auth'
import { err } from '../../lib/result'
import { fetchKeeperToolResultApi, type FetchKeeperToolResultOptions } from './keeper-tool-result-read'
import { readKeeperToolCalls } from './keeper-tool-calls-read'
import { NOT_KEPT } from './connector-call-window'
import { connectorCalls, type TimelineCall, type TimelineCallSummary, type TimelineFilters, type TimelineSource } from './connector-timeline-model'

export interface KeeperCalls {
  readonly name: string
  readonly rows: readonly (TimelineCall | TimelineCallSummary)[]
  readonly failed?: boolean
  readonly warning?: string
  /** More calls than the limit matched, and the oldest were left out. */
  readonly full?: boolean
  /** When the oldest call this read went through was made, in Unix seconds. */
  readonly from?: number
  /** The log keeps no call from before this, and the period began earlier. */
  readonly keptFrom?: number
  /** The log lost calls, and does not say which. */
  readonly lost?: boolean
  readonly clockReversed?: boolean
}

type Selection = Pick<TimelineFilters, 'keepers' | 'services'>

// The log index serializes its reads: a roster read keeps this many in flight.
export const TAIL_READ_WIDTH = 3

// Prefer selected Keepers on the next available slot. Only reorder unclaimed
// sources. The rest still contribute to counts and remain available on reset.
function historyQueue(sources: readonly TimelineSource[], selection?: () => Selection) {
  const remaining = new Set(sources)
  let previous: Selection | undefined
  let preferred: TimelineSource[] = []
  return () => {
    const current = selection?.()
    if (current !== previous) {
      previous = current
      const keepers = new Set(current?.keepers)
      const services = new Set(current?.services)
      preferred = !keepers.size && !services.size ? [] : Array.from(remaining).filter(source =>
        (!keepers.size || keepers.has(source.name))
        && (!services.size || source.connections.some(c => services.has(c.providerId))),
      ).reverse()
    }
    const source = preferred.pop() ?? remaining.values().next().value
    if (source) remaining.delete(source)
    return source
  }
}

// Only the already connected, readable Keepers. Surface each finished tail
// immediately. The log index serializes its reads, so don't flood it with the
// whole roster while competing with interactive reads.
export async function readConnectorCalls(
  sources: readonly TimelineSource[], limit: number, signal: AbortSignal,
  publish: (page: KeeperCalls) => void, read: typeof readKeeperToolCalls = readKeeperToolCalls,
  selection?: () => Selection,
  readSummary?: (source: TimelineSource, limit: number, signal: AbortSignal) => Promise<KeeperCalls>,
): Promise<void> {
  const epoch = currentSessionEpoch()
  const active = () => !signal.aborted && currentSessionEpoch() === epoch
  const next = historyQueue(sources, selection)
  async function worker() {
    while (active()) {
      const source = next()
      if (!source) return
      const name = source.name
      let page: KeeperCalls = { name, rows: [], failed: true }
      try {
        if (readSummary) {
          page = await readSummary(source, limit, signal)
          if (active()) publish(page)
          continue
        }
        const response = await read(name, limit, signal)
        if (!active()) return
        if (response.ok && response.value.keeper === name) {
          const { entries, health, count } = response.value
          // 'stale' reports only the age of this Keeper's newest row; rows the log
          // lost arrive as 'coverage_gap'. Age alone does not make a read partial.
          const rows = connectorCalls(source, entries)
          const warning = health === 'coverage_gap' ? '기록 공백'
            : response.value.window?.partial ? NOT_KEPT
              : response.value.window?.scope === 'connector_failures' && rows.length !== entries.length ? '연결 정보 불일치' : undefined
          // A period read says itself whether the period held more rows.
          const full = response.value.window ? response.value.window.truncated : count >= limit
          const from = entries.length ? entries.reduce((first, { ts }) => Math.min(first, ts), Infinity) : undefined
          const keptFrom = response.value.window?.partial ? response.value.window.ledgerFrom : undefined
          page = { name, rows, full, from, keptFrom, lost: health === 'coverage_gap', warning, clockReversed: response.value.window?.clockReversed }
        }
      } catch {
        // One unreadable tail cannot make a healthy Keeper's rows disappear.
      }
      if (active()) publish(page)
    }
  }
  await Promise.all(Array.from({ length: Math.min(TAIL_READ_WIDTH, sources.length) }, worker))
}

type FirstPage = Awaited<ReturnType<typeof fetchKeeperToolResultApi>>
export type ReadTimelinePage = (
  keeper: string, execution: string, bytes: number, signal: AbortSignal, opts?: FetchKeeperToolResultOptions,
) => Promise<FirstPage>

export interface TimelineReader {
  readonly read: ReadTimelinePage
  readonly focus: (rows: readonly TimelineCall[]) => void
}

function failure(kind: 'aborted' | 'decode' | 'network', message: string): FirstPage {
  return err({ kind, message, retryable: kind === 'network', status: null, code: null })
}

// A row owns its place in the queue. Once sent, the timeline owns the read:
// newly arriving histories can move the row offscreen and back. Aborting and
// immediately replacing those requests floods the server even with four slots.
export function timelinePageReader(scope: AbortSignal, read = fetchKeeperToolResultApi): TimelineReader {
  const epoch = currentSessionEpoch()
  const pages = new Map<string, Promise<FirstPage>>()
  const pending = new Map<string, { keeper: string; execution: string; controller: AbortController }>()
  const waiting = new Set<() => void>()
  let active = 0
  const cancelled = failure('aborted', '조회가 취소되었습니다.')
  const ended = () => scope.aborted || currentSessionEpoch() !== epoch
  // An explicit filter/sort is different from an arriving history: let the
  // requested results take the slots previously used by unrelated rows.
  function focus(rows: readonly TimelineCall[]) {
    for (const [key, task] of pending) {
      if (rows.some(row => row.source.name === task.keeper && row.entry.execution_id?.trim() === task.execution)) continue
      pages.delete(key)
      pending.delete(key)
      task.controller.abort()
    }
  }
  async function original(
    keeper: string, execution: string, bytes: number, signal: AbortSignal, opts?: FetchKeeperToolResultOptions,
  ): Promise<FirstPage> {
    try {
      const response = await read(keeper, execution, bytes, signal, opts)
      if (ended() || signal.aborted) return cancelled
      if (response.ok && response.value.executionId !== execution) {
        return failure('decode', '호출과 결과의 실행 ID가 다릅니다.')
      }
      return response
    } catch {
      return ended() || signal.aborted ? cancelled : failure('network', '원본 결과를 읽지 못했습니다.')
    }
  }
  const request: ReadTimelinePage = async (keeper, execution, bytes, signal, opts) => {
    const stale = () => signal.aborted || ended()
    if (stale()) return cancelled
    const key = JSON.stringify([keeper, execution, bytes, opts?.original ?? null])
    const receive = async (page: Promise<FirstPage>) => {
      const response = await page
      return stale() ? cancelled : response
    }
    const existing = pages.get(key)
    if (existing) return receive(existing)
    if (active >= 4) {
      const granted = await new Promise<boolean>(resolve => {
        const queued = AbortSignal.any([signal, scope])
        const start = () => {
          queued.removeEventListener('abort', abort)
          waiting.delete(start)
          resolve(true)
        }
        const abort = () => { waiting.delete(start); resolve(false) }
        queued.addEventListener('abort', abort, { once: true })
        waiting.add(start)
      })
      if (!granted) return cancelled
    } else active++
    try {
      if (stale()) return cancelled
      // Another consumer of this execution may have acquired a slot first.
      const started = pages.get(key)
      if (started) return receive(started)
      const controller = new AbortController()
      pending.set(key, { keeper, execution, controller })
      const page = original(keeper, execution, bytes, AbortSignal.any([scope, controller.signal]), opts)
      pages.set(key, page)
      const response = await page
      if (pages.get(key) !== page) return cancelled
      pending.delete(key)
      if (!response.ok || response.value.state !== 'page' || !response.value.eof
        || response.value.isError || response.value.offset !== 0) {
        pages.delete(key)
      }
      return stale() ? cancelled : response
    } finally {
      const next = waiting.values().next().value
      if (next) next()
      else active--
    }
  }
  return { read: request, focus }
}
