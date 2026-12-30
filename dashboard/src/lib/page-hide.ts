import { useEffect, useEffectEvent } from 'react'

/** The browser can keep a page it left. `forget` empties what must not be found in it. */
export function useForgetOnPageHide(forget: () => void): void {
  const onHide = useEffectEvent(forget)
  useEffect(() => {
    const listener = () => onHide()
    window.addEventListener('pagehide', listener)
    return () => window.removeEventListener('pagehide', listener)
  }, [])
}
