import { useCallback, useEffect, useMemo, useState } from 'react'
import type { MemoryTabWorldMemoryQuery$data } from '../../../__generated__/MemoryTabWorldMemoryQuery.graphql'
import { fetchPulseCandleDigest } from '../../../api/candle-relay'
import { useFollowedReads } from '../../../core/followed-reads'
import { subscribeObserverResync } from '../../../core/observer'
import { observedFailed, observedLoading, observedValue, resourceCache, type Observed } from '../../../core/resource-cache'
import type { ApiError } from '../../../core/transport'
import type { Result } from '../../../lib/result'
import { useLatestRead } from '../../../lib/use-request'
import { loadKeeperRoster } from '../../keepers/keeper-roster-read'
import { useRunningTurns } from '../../runtime/use-running-turns'
import { executionKey, loadTaskSources, planningKey, useWorkTaskSources, type ExecutionTasks, type PlanningTasks } from '../../work/task-sources'
import { useBoardNotices } from '../board/board-notices'
import type { WorldMemoryChronology, WorldMemoryNow } from '../world-memory-chronology-model'
import { currentMemory } from './current-memory'
import { archive, board, candle, goals, keepers, tasks, unread, type District, type MemoryScope, type Scene } from './scene'
import { readSquare } from './world-board'

const LEDGER = ['candle_ledger'] as const

export interface LiveWorldProps {
  readonly lastRead: { readonly at: number; readonly failed: boolean } | null
  readonly scope: MemoryScope
  readonly setScope: (scope: MemoryScope) => void
  readonly limits: MemoryTabWorldMemoryQuery$data['worldMemory']['observerLimits'] | null
  readonly memory: WorldMemoryChronology | 'loading' | 'unavailable' | 'stale'
  readonly current: WorldMemoryNow | 'loading' | 'unavailable' | 'stale'
  readonly onRefresh: () => void
}

// Owned by the mounted scene and its session only. The old post may have
// become private. Do not use it as evidence while reading the change.
function useSnapshot<T>(fetch: (signal: AbortSignal) => Promise<Result<T, ApiError>>) {
  const { run } = useLatestRead()
  const [value, setValue] = useState<Observed<T>>(observedLoading)
  const read = useCallback(() => {
    void run(async (signal, wanted) => {
      setValue(observedLoading())
      const result = await fetch(signal)
      if (wanted()) setValue(result.ok ? observedValue(result.value) : observedFailed(result.error))
    })
  }, [fetch, run])
  useEffect(read, [read])
  return [value, read] as const
}

export function useScene({ memory, current, lastRead, onRefresh }: LiveWorldProps, scope: MemoryScope) {
  const { turns, previews } = useRunningTurns()
  useWorkTaskSources(true)
  const execution = resourceCache.observe<ExecutionTasks>(executionKey).value
  const planning = resourceCache.observe<PlanningTasks>(planningKey).value
  const [posts, readPosts] = useSnapshot(readSquare)
  const [digest, readDigest] = useSnapshot(fetchPulseCandleDigest)
  const [opening, setOpening] = useState<string | null>(null)
  useEffect(() => {
    if (digest.kind !== 'value') return
    if (digest.data.ledger_state === 'missing') setOpening(null)
    else setOpening(previous => previous ?? digest.data.circulating_milli)
  }, [digest])
  useBoardNotices(readPosts)
  useEffect(() => subscribeObserverResync(readPosts), [readPosts])
  useFollowedReads(LEDGER, readDigest)
  const scene: Scene = {
    turn: useMemo(() => keepers({ turns, previews }), [turns, previews]),
    task: useMemo(() => tasks(execution), [execution]),
    goal: useMemo(() => goals(planning), [planning]),
    memory: useMemo<District>(() => {
      const snapshot = scope === 'current'
        ? typeof current === 'string' ? { ...unread(current), memoryScope: scope } : currentMemory(current)
        : typeof memory === 'string' ? unread(memory) : archive(memory)
      return lastRead ? { ...snapshot, onlyAdditions: true } : snapshot
    }, [memory, current, scope, lastRead]),
    board: useMemo(() => board(posts), [posts]),
    candle: useMemo(() => candle(digest, opening), [digest, opening]),
  }
  function refresh() {
    onRefresh()
    void loadKeeperRoster('manual')
    void loadTaskSources('manual')
    readPosts()
    readDigest()
  }
  return { scene, refresh }
}
