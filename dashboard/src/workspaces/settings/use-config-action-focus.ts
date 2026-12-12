import { useLayoutEffect, useRef, type MouseEvent } from 'react'

// Disabling a busy submit button can put focus on the document. Let a
// keyboard user read the feedback without interrupting work they started
// elsewhere while the request was in flight.
export function useConfigActionFocus(busy: boolean) {
  const submitter = useRef<HTMLButtonElement | null>(null)
  const resultRef = useRef<HTMLElement>(null)
  const errorRef = useRef<HTMLElement>(null)

  useLayoutEffect(() => {
    const button = submitter.current
    if (!button || busy) return
    submitter.current = null
    const doc = button.ownerDocument
    if (doc.activeElement !== doc.body && doc.activeElement !== button) return
    const target = errorRef.current ?? resultRef.current ?? button
    target.focus()
  })

  const rememberSubmitter = (event: MouseEvent<HTMLButtonElement>) => {
    const button = event.currentTarget
    submitter.current = event.detail === 0 && button === button.ownerDocument.activeElement ? button : null
  }
  return { rememberSubmitter, resultRef, errorRef }
}
