/** Whether the Lanes screen has room for a look. */

import { useLayoutEffect, useState, type RefObject } from 'react'
import { viewportHeight } from '../../../shell/shell-state'

/** With less than this the words of the pictures run into one another. The list has room in any window. */
const LEAST_WIDTH_PX = 1040
/** Of the window and not of the screen: a list is as high as it is long, and the bar with approvals above it comes and goes. */
const LEAST_WINDOW_HEIGHT_PX = 600

/** Observe the pane only when its size can actually switch between the list
 * and a picture. A phone can show the list even with a saved desktop look. */
export function useTooSmall(screen: RefObject<HTMLElement | null>, requested: boolean): boolean {
  const [narrow, setNarrow] = useState(false)
  useLayoutEffect(() => {
    const element = screen.current
    if (!requested || element === null) return undefined
    const read = () => {
      const width = element.offsetWidth
      // A screen that is not laid out has no width, which says nothing of its room.
      if (width > 0) setNarrow(width < LEAST_WIDTH_PX)
    }
    read()
    // Changing the scene changes the pane itself. Let this delivery finish
    // before mounting or removing its canvas, and measure the latest width.
    let frame: number | null = null
    const observer = new ResizeObserver(() => {
      if (frame !== null) return
      frame = requestAnimationFrame(() => {
        frame = null
        if (element.isConnected) read()
      })
    })
    observer.observe(element)
    return () => {
      observer.disconnect()
      if (frame !== null) cancelAnimationFrame(frame)
    }
  }, [screen, requested])
  return requested && (narrow || viewportHeight.value < LEAST_WINDOW_HEIGHT_PX)
}
