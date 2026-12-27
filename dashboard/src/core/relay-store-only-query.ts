/** A view of a query whose network read is managed by the caller. */
import { useCallback, useEffect, useRef, useState } from 'react'
import { loadQuery, useRelayEnvironment, type PreloadedQuery } from 'react-relay'
import type { GraphQLTaggedNode, OperationType } from 'relay-runtime'

/** Clearing a view also has a place in the order of updates. */
interface View<Q extends OperationType> {
  readonly queryRef: PreloadedQuery<Q> | null
}

export function useStoreOnlyQuery<Q extends OperationType>(query: GraphQLTaggedNode) {
  const environment = useRelayEnvironment()
  const views = useRef(new Set<View<Q>>())
  const [view, setView] = useState<View<Q> | null>(null)

  const show = useCallback((variables: Q['variables'] | null) => {
    const next = {
      queryRef: variables === null ? null : loadQuery<Q>(environment, query, variables, { fetchPolicy: 'store-only' }),
    }
    views.current.add(next)
    setView(next)
  }, [environment, query])

  // A click or a layout effect can prepare the next view before this effect
  // runs. Release only views older than the one React committed, including
  // any it skipped drawing. The next view still needs its reference.
  useEffect(() => {
    if (view === null) return
    for (const held of views.current) {
      if (held === view) break
      held.queryRef?.dispose()
      views.current.delete(held)
    }
  }, [view])

  // The Board and Wiki unmount their readers when closed. Hiding a reader
  // with React Activity would also run this cleanup while preserving state.
  useEffect(() => {
    const retained = views.current
    return () => {
      for (const held of retained) held.queryRef?.dispose()
      retained.clear()
    }
  }, [])

  return [view?.queryRef ?? null, show] as const
}
