import { type RefObject, useLayoutEffect, useRef, type FocusEvent as ReactFocusEvent } from 'react'
import type { WorldMemoryChronicleEvent } from './world-memory-chronology-model'

interface FocusedAction {
  readonly button: HTMLButtonElement
  readonly original: WorldMemoryChronicleEvent
  current: WorldMemoryChronicleEvent
}

export type ChronicleActionFocus = (event: WorldMemoryChronicleEvent) => {
  readonly ref: (button: HTMLButtonElement | null) => void
  readonly onFocus: (event: ReactFocusEvent) => void
  readonly onBlur: (event: ReactFocusEvent) => void
}

export function useChronicleActionFocus(heading: RefObject<HTMLHeadingElement | null>): ChronicleActionFocus {
  const focused = useRef<FocusedAction | null>(null)

  useLayoutEffect(() => {
    const action = focused.current
    if (!action) return
    const { button, original, current } = action
    const doc = button.ownerDocument
    const retainedFocus = doc.activeElement === button
    const removedFocus = !button.isConnected && doc.activeElement === doc.body
    if (!retainedFocus && !removedFocus) {
      focused.current = null
      return
    }
    if (retainedFocus && original.seq === current.seq && original.currentClaimId === current.currentClaimId) return
    focused.current = null
    const target = heading.current
    if (target && !target.closest('[hidden]')) target.focus({ preventScroll: true })
  })

  return (event) => ({
    ref: (button) => {
      const action = focused.current
      if (button && action?.button === button) action.current = event
    },
    onFocus: ({ currentTarget }) => {
      if (currentTarget instanceof HTMLButtonElement) {
        focused.current = { button: currentTarget, original: event, current: event }
      }
    },
    onBlur: ({ currentTarget, relatedTarget }) => {
      const action = focused.current
      if (!action || action.button !== currentTarget) return
      if (relatedTarget !== null) {
        focused.current = null
        return
      }
      // Some browsers dispatch blur before detaching the control. Ordinary
      // blur can be cleared once we know the control remains mounted.
      queueMicrotask(() => {
        if (focused.current === action && action.button.isConnected
          && action.button.ownerDocument.activeElement !== action.button) focused.current = null
      })
    },
  })
}
