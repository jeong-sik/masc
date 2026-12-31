/** Where the hand last was, and what it meant: a press on the look, one inside what hangs over it, or one elsewhere. */

import { useEffect, useMemo, useRef, type RefObject } from 'react'
import { registerShortcutLayer } from '../../../core/shortcut-dispatcher'
import { isDismissEscape } from '../../../lib/keyboard'
import type { Point } from './look-hang'

export interface Press {
  /** On the stage, in its pixels. Null when the last thing done was done with a key. */
  readonly at: RefObject<Point | null>
  /** The look did something with the press that is on its way, so it closes nothing. */
  readonly take: () => void
}

export function usePress({ frame, stage, over, isUp, close, onRelease }: {
  readonly frame: RefObject<HTMLElement | null>
  readonly stage: RefObject<HTMLElement | null>
  readonly over: RefObject<HTMLElement | null>
  readonly isUp: () => boolean
  /** A press elsewhere, or Escape. */
  readonly close: () => void
  readonly onRelease: () => void
}): Press {
  const at = useRef<Point | null>(null)
  const taken = useRef(false)
  const latest = useRef({ isUp, close, onRelease })
  latest.current = { isUp, close, onRelease }

  useEffect(() => {
    const end = new AbortController()
    const listen = { capture: true, signal: end.signal }
    const follow = (event: PointerEvent) => {
      const room = stage.current?.getBoundingClientRect()
      if (room !== undefined) at.current = { x: event.clientX - room.x, y: event.clientY - room.y }
    }
    window.addEventListener('pointerdown', (event) => {
      follow(event)
      // Words that are marked in the card may end outside it.
      taken.current = over.current !== null && event.composedPath().includes(over.current)
    }, listen)
    window.addEventListener('pointerup', (event) => { follow(event); latest.current.onRelease() }, listen)
    window.addEventListener('pointercancel', () => latest.current.onRelease(), listen)
    window.addEventListener('keydown', () => { at.current = null }, listen)
    // The look hears a click before the page does, so by now it has opened what was pressed.
    document.addEventListener('click', (event) => {
      if (taken.current) { taken.current = false; return }
      if (latest.current.isUp() && over.current !== null && !event.composedPath().includes(over.current)) latest.current.close()
    }, { signal: end.signal })
    const disposeEscape = registerShortcutLayer(
      'workspace',
      (event) => {
        if (!latest.current.isUp() || !isDismissEscape(event)) return false
        if (!(event.target instanceof Node) || (event.target !== document.body && !frame.current?.contains(event.target))) return false
        event.preventDefault()
        latest.current.close()
        return true
      },
      { id: 'lanes:look-press', allowInEditable: true },
    )
    return () => {
      disposeEscape()
      end.abort()
    }
  }, [frame, stage, over])

  return useMemo(() => ({ at, take: () => { taken.current = true } }), [])
}
