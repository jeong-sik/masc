import { useLayoutEffect, useRef } from 'react'

/** A press this soon after something new came under the hand was aimed at what stood there before. */
export const SETTLE_MS = 500

/** Whether `shown` has stood in its place long enough to be pressed. Another value means that something else came there. */
export function useSettled(shown: string): () => boolean {
  const since = useRef(0)
  useLayoutEffect(() => {
    since.current = performance.now()
  }, [shown])
  return () => performance.now() - since.current >= SETTLE_MS
}
