import { useEffect, useRef } from 'react'
import { sessionEpoch } from '../core/auth'

/** Calls `onAdvance` once for each session change, as it happens and not at the next render. */
export function useEpochAdvance(epoch: number, onAdvance: () => void): void {
  const latest = useRef(onAdvance)
  latest.current = onAdvance
  const lastEpochRef = useRef(epoch)
  useEffect(() => {
    const advance = (nextEpoch: number) => {
      if (lastEpochRef.current === nextEpoch) return
      lastEpochRef.current = nextEpoch
      latest.current()
    }
    advance(epoch)
    return sessionEpoch.subscribe(advance)
  }, [epoch])
}
