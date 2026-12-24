import { useEffect, useMemo, useRef } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'

/** What the mounted chat shows, for work that answers after an await. */
export interface ChatScope {
  readonly isMounted: () => boolean
  readonly shows: (keeperName: string) => boolean
  /** Called once the chat has drawn another Keeper. */
  readonly show: (keeperName: string) => void
  /** Notes the Keeper and the browser session now. The answer tells later
   *  whether both are still on screen. */
  readonly hold: (keeperName: string) => () => boolean
}

export function useChatScope(keeperName: string): ChatScope {
  const mounted = useRef(true)
  const shown = useRef(keeperName)
  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
    }
  }, [])
  return useMemo(() => ({
    isMounted: () => mounted.current,
    shows: (name) => shown.current === name,
    show: (name) => {
      shown.current = name
    },
    hold: (name) => {
      const epoch = currentSessionEpoch()
      return () => mounted.current && shown.current === name && isEpochCurrent(epoch)
    },
  }), [])
}
