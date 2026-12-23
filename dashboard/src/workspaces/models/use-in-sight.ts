/**
 * Keeps what a person opened in sight. It opens under what they pressed, which may be at the foot of the
 * window, and it grows there too: `grown` names what it grew for, such as the model that was just picked.
 */

import { useEffect, useRef } from 'react'
import { prefersReducedMotion } from '../../components/common/pan-zoom'

export function useInSight<T extends HTMLElement>(grown = '') {
  const opened = useRef<T>(null)
  useEffect(() => {
    opened.current?.scrollIntoView({ block: 'nearest', behavior: prefersReducedMotion() ? 'instant' : 'smooth' })
  }, [grown])
  return opened
}
