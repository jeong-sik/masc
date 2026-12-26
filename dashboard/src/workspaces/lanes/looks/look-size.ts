/** Whether the Lanes screen has room for a look. */

import { useLayoutEffect, useState, type RefObject } from 'react'
import { viewportHeight } from '../../../shell/shell-state'

/** With less than this the words of the pictures run into one another. The list has room in any window. */
const LEAST_WIDTH_PX = 1040
/** Of the window and not of the screen: a list is as high as it is long, and the bar with approvals above it comes and goes. */
const LEAST_WINDOW_HEIGHT_PX = 600

/** Whether the screen is too small for a look, followed while the window or the menu beside it changes. */
export function useTooSmall(screen: RefObject<HTMLElement | null>): boolean {
  const [narrow, setNarrow] = useState(false)
  useLayoutEffect(() => {
    const element = screen.current
    if (element === null) return undefined
    const read = () => {
      const width = element.offsetWidth
      // A screen that is not laid out has no width, which says nothing of its room.
      if (width > 0) setNarrow(width < LEAST_WIDTH_PX)
    }
    read()
    const observer = new ResizeObserver(read)
    observer.observe(element)
    return () => observer.disconnect()
  }, [screen])
  return narrow || viewportHeight.value < LEAST_WINDOW_HEIGHT_PX
}
