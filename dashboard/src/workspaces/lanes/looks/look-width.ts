/** Whether the Lanes screen has room for a look. */

import { useLayoutEffect, useState, type RefObject } from 'react'

/** Below this width the words of the pictures run into one another. The list has room at any width. */
const LEAST_PX = 1040

/** Whether the screen is too narrow for a look, followed while the window or the menu beside it changes its width. */
export function useTooNarrow(screen: RefObject<HTMLElement | null>): boolean {
  const [narrow, setNarrow] = useState(false)
  useLayoutEffect(() => {
    const element = screen.current
    if (element === null) return undefined
    const read = () => {
      const width = element.offsetWidth
      // A screen that is not laid out has no width, which says nothing of its room.
      if (width > 0) setNarrow(width < LEAST_PX)
    }
    read()
    const observer = new ResizeObserver(read)
    observer.observe(element)
    return () => observer.disconnect()
  }, [screen])
  return narrow
}
