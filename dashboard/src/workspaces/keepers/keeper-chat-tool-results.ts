import { useCallback, useEffect, useRef, useState } from 'react'
import { authSession, canAccessAdmin } from '../../core/auth'
import { canAccessKeeperPrivateContent, keeperOwnershipKey } from './keeper-access'
import type { ChatScope } from './keeper-chat-scope'
import { fetchKeeperToolResultApi } from './keeper-tool-result-read'
import {
  TOOL_RESULT_PAGE_BYTES,
  applyToolResultError,
  applyToolResultPage,
  fetchToolResultContinuation,
  readStoredOriginal,
  type ToolResultState,
} from './tool-result-state'
import type { KeeperRosterItem } from './types'

const MAX_KEPT_RESULTS = 50

type ResultsByExecution = Readonly<Record<string, ToolResultState>>

/** `automatic` asks once per execution. `explicit` is the reader's own ask and
 *  goes out again. `settled` reads the record again after its turn ended. */
type ToolResultRequest = 'automatic' | 'explicit' | 'settled'

/** The recorded originals of the tool calls on screen, by execution. */
export interface ToolResults {
  readonly byExecution: ResultsByExecution
  readonly current: () => ResultsByExecution
  readonly wasRequested: (executionId: string) => boolean
  readonly request: (executionId: string, request?: ToolResultRequest) => Promise<void>
  readonly loadMore: (executionId: string, maxPages: number) => Promise<void>
  readonly reset: () => void
}

function withResult(prev: ResultsByExecution, key: string, entry: ToolResultState): ResultsByExecution {
  const next: Record<string, ToolResultState> = { ...prev }
  delete next[key]
  next[key] = entry
  const keys = Object.keys(next)
  while (keys.length > MAX_KEPT_RESULTS) {
    const oldest = keys.shift()
    if (oldest) delete next[oldest]
  }
  return next
}

export function useToolResults(keeper: KeeperRosterItem, scope: ChatScope, canReadPrivate: boolean): ToolResults {
  const ownershipKey = keeperOwnershipKey(keeper.ownership)
  const [byExecution, setByExecution] = useState<ResultsByExecution>({})
  const latest = useRef(byExecution)
  latest.current = byExecution
  // A key stays here after its result leaves the cache. Otherwise, with more
  // open cards than the cache holds, each automatic read would evict a result
  // and set off the next read without end.
  const requested = useRef<Set<string>>(new Set())
  const controllers = useRef<Map<string, AbortController>>(new Map())

  const store = useCallback((key: string, entry: ToolResultState) => {
    latest.current = withResult(latest.current, key, entry)
    setByExecution((prev) => {
      const next = withResult(prev, key, entry)
      latest.current = next
      return next
    })
  }, [])

  const abortAll = useCallback(() => {
    for (const controller of controllers.current.values()) controller.abort()
    controllers.current.clear()
  }, [])
  useEffect(() => abortAll, [abortAll])

  const reset = useCallback(() => {
    abortAll()
    requested.current.clear()
    latest.current = {}
    setByExecution({})
  }, [abortAll])
  useEffect(() => {
    if (!canReadPrivate) reset()
  }, [canReadPrivate, reset])

  /** Starts the one read an execution may have. `isCurrent` fails once another
   *  read replaced it, or the chat may no longer show its answer. */
  const beginRead = useCallback((executionId: string) => {
    const controller = new AbortController()
    controllers.current.set(executionId, controller)
    const stillShown = scope.hold(keeper.name)
    const isOwn = () => controllers.current.get(executionId) === controller
    return {
      signal: controller.signal,
      isOwn,
      isCurrent: () =>
        stillShown()
        && canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())
        && isOwn()
        && !controller.signal.aborted,
      end: () => {
        if (isOwn()) controllers.current.delete(executionId)
      },
    }
  }, [keeper.name, ownershipKey, scope])

  const request = useCallback(async (executionId: string, kind: ToolResultRequest = 'automatic') => {
    if (!canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())) return
    const id = executionId.trim()
    if (!id) return
    if (kind === 'automatic') {
      if (requested.current.has(id) || controllers.current.has(id)) return
    } else {
      controllers.current.get(id)?.abort()
      controllers.current.delete(id)
    }
    requested.current.add(id)
    const read = beginRead(id)
    /** A read that lost its place gives the execution back to a later ask. */
    const isLate = () => {
      if (read.isCurrent()) return false
      if (read.isOwn()) requested.current.delete(id)
      return true
    }
    store(id, { status: 'loading' })
    try {
      // Keep the settled read separate from the otherwise identical in-flight
      // preview a second pane may still be awaiting.
      const res = await fetchKeeperToolResultApi(keeper.name, id, TOOL_RESULT_PAGE_BYTES, read.signal,
        kind === 'settled' ? { offset: 0 } : undefined)
      if (isLate()) return
      if (!res.ok) {
        requested.current.delete(id)
        if (res.error.kind === 'epoch_stale' || res.error.kind === 'aborted') return
        store(id, applyToolResultError(undefined, res.error))
        return
      }
      if (res.value.state === 'pending') requested.current.delete(id)
      const recorded = applyToolResultPage(undefined, res.value)
      // The operator route holds the artifact a stored reference names. The
      // recorded page and the artifact's first page reach the card together,
      // so the marker does not flash before the original replaces it.
      const next = canAccessAdmin(authSession.peek())
        ? await readStoredOriginal({
          read: fetchKeeperToolResultApi,
          keeperName: keeper.name, executionId: id, recorded, signal: read.signal,
        })
        : recorded
      if (isLate()) return
      store(id, next)
    } finally {
      read.end()
    }
  }, [keeper.name, ownershipKey, beginRead, store])

  const loadMore = useCallback(async (executionId: string, maxPages: number) => {
    if (!canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())) return
    const id = executionId.trim()
    if (!id || controllers.current.has(id)) return
    const initialState = latest.current[id]
    if (!initialState || initialState.status !== 'loaded' || initialState.eof || initialState.isBinary) return
    const read = beginRead(id)
    try {
      await fetchToolResultContinuation({
        keeperName: keeper.name,
        executionId: id,
        initialState,
        maxPages,
        signal: read.signal,
        isCurrent: read.isCurrent,
        onUpdate: (next) => {
          if (read.isCurrent()) store(id, next)
        },
      })
    } finally {
      read.end()
    }
  }, [keeper.name, ownershipKey, beginRead, store])

  return {
    byExecution,
    current: useCallback(() => latest.current, []),
    wasRequested: useCallback((executionId: string) => requested.current.has(executionId), []),
    request,
    loadMore,
    reset,
  }
}

/** Reads the results of the cards that are open, once each. */
export function useOpenToolResults(
  results: ToolResults,
  executionIds: readonly string[],
  owner: { readonly keeperName: string; readonly canReadPrivate: boolean; readonly mode: string },
): void {
  const { current, wasRequested, request } = results
  const wanted = executionIds.join('\0')
  useEffect(() => {
    if (!owner.canReadPrivate || !wanted) return
    for (const id of wanted.split('\0').filter(Boolean)) {
      if (!current()[id] && !wasRequested(id)) void request(id)
    }
  }, [owner.canReadPrivate, wanted, owner.keeperName, owner.mode, current, wasRequested, request])
}
