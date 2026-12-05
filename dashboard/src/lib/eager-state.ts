import { useCallback, useRef, useState } from 'react'

export type SetEagerState<S> = (next: S | ((prev: S) => S)) => void

/**
 * useState whose updater function runs when the setter is called.
 *
 * React may run an updater later, while it renders. An updater that also writes
 * somewhere else (a flag, a list, a record the caller reads on the next line)
 * then writes too late, and the caller reads the old value. Preact ran the
 * updater inside the setter, and code written for it counts on that.
 *
 * Here the setter runs the updater at once, against the newest value, and hands
 * React the result. `latest` holds that newest value, including a change React
 * has not rendered yet. It is read-only: the setter is the one way to change it.
 */
export function useEagerState<S>(
  initial: S | (() => S),
): readonly [state: S, set: SetEagerState<S>, latest: { readonly current: S }] {
  const [state, setState] = useState(initial)
  const latest = useRef(state)
  const set = useCallback<SetEagerState<S>>((next) => {
    const value = typeof next === 'function' ? (next as (prev: S) => S)(latest.current) : next
    if (Object.is(value, latest.current)) return
    latest.current = value
    // As a function, so that a state that is itself a function is not called as an updater.
    setState(() => value)
  }, [])
  return [state, set, latest]
}
