import { currentSessionEpoch } from '../../core/auth'
import { err } from '../../lib/result'
import { fetchKeeperToolCallsApi, fetchKeeperToolResultApi } from './keepers-api'
import { connectorCalls, type TimelineCall, type TimelineSource } from './connector-timeline-model'

export interface KeeperCalls {
  readonly name: string
  readonly rows: readonly TimelineCall[]
  readonly failed?: boolean
  readonly warning?: string
  readonly full?: boolean
}

// Only the already connected, readable Keepers. Surface each finished tail
// immediately. The log index serializes its reads, so don't flood it with the
// whole roster while competing with interactive reads.
export async function readConnectorCalls(
  sources: readonly TimelineSource[], limit: number, signal: AbortSignal,
  publish: (page: KeeperCalls) => void, read = fetchKeeperToolCallsApi,
): Promise<void> {
  const epoch = currentSessionEpoch()
  const active = () => !signal.aborted && currentSessionEpoch() === epoch
  const todo = sources.values()
  async function worker() {
    while (active()) {
      const source = todo.next().value
      if (!source) return
      const name = source.name
      let page: KeeperCalls = { name, rows: [], failed: true }
      try {
        const response = await read(name, limit, signal, 'workspace')
        if (!active()) return
        if (response.ok && response.value.keeper === name && response.value.entries.every(r => r.keeper === name)) {
          const { entries, health, retained } = response.value
          const warning = retained ? '이전 조회 기록' : health === 'coverage_gap' ? '기록 공백'
            : health === 'stale' ? '오래된 기록' : undefined
          page = { name, rows: connectorCalls(source, entries), full: entries.length >= limit, warning }
        }
      } catch {
        // One unreadable tail cannot make a healthy Keeper's rows disappear.
      }
      if (active()) publish(page)
    }
  }
  await Promise.all(Array.from({ length: Math.min(3, sources.length) }, worker))
}

type FirstPage = Awaited<ReturnType<typeof fetchKeeperToolResultApi>>
export type ReadTimelinePage = (keeper: string, execution: string, bytes: number, signal: AbortSignal) => Promise<FirstPage>

function failure(kind: 'aborted' | 'decode' | 'network', message: string): FirstPage {
  return err({ kind, message, retryable: kind === 'network', status: null, code: null })
}

// This reader belongs to one mounted timeline and its session, roster and
// refresh. Filtering it cannot re-fetch completed pages. Never share private
// results across views or reuse an incomplete page for an explicit retry.
export function timelinePageReader(read = fetchKeeperToolResultApi): ReadTimelinePage {
  const epoch = currentSessionEpoch()
  const complete = new Map<string, FirstPage>()
  const waiting = new Set<() => void>()
  let active = 0
  const cancelled = failure('aborted', '조회가 취소되었습니다.')
  return async (keeper, execution, bytes, signal) => {
    const stale = () => signal.aborted || currentSessionEpoch() !== epoch
    if (stale()) return cancelled
    const key = JSON.stringify([keeper, execution, bytes])
    const existing = complete.get(key)
    if (existing) return existing
    if (active >= 4) {
      const granted = await new Promise<boolean>(resolve => {
        const start = () => {
          signal.removeEventListener('abort', abort)
          waiting.delete(start)
          resolve(true)
        }
        const abort = () => { waiting.delete(start); resolve(false) }
        signal.addEventListener('abort', abort, { once: true })
        waiting.add(start)
      })
      if (!granted) return cancelled
    } else active++
    try {
      if (stale()) return cancelled
      const response = await read(keeper, execution, bytes, signal)
      if (stale()) return cancelled
      if (response.ok) {
        const result = response.value
        if (result.executionId !== execution) return failure('decode', '호출과 결과의 실행 ID가 다릅니다.')
        if (result.state === 'page' && result.eof && !result.isError && result.offset === 0) complete.set(key, response)
      }
      return response
    } catch {
      return stale() ? cancelled : failure('network', '원본 결과를 읽지 못했습니다.')
    } finally {
      const next = waiting.values().next().value
      if (next) next()
      else active--
    }
  }
}
