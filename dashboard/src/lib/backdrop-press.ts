import { useRef, type MouseEvent, type PointerEvent } from 'react'

/**
 * Closes a window on a press beside it. A selection of text that begins in the
 * window and ends beside it closes nothing: the browser sends its click to the
 * element that holds both ends, and that is the backdrop.
 */
export function useBackdropPress(close: () => void) {
  const isFromWindow = useRef(false)
  return {
    onPointerDown: (event: PointerEvent) => { isFromWindow.current = event.target !== event.currentTarget },
    onClick: (event: MouseEvent) => {
      if (event.target === event.currentTarget && !isFromWindow.current) close()
      isFromWindow.current = false
    },
  }
}
