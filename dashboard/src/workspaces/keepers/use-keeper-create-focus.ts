import { useLayoutEffect, useRef } from 'react'

// The request disables both the name field and the submit button. Put focus
// inside their dialog before the browser can drop it to the page.
export function useKeeperCreateFocus(error: string | null) {
  const actions = useRef<HTMLDivElement>(null)
  const alert = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    if (error && actions.current && actions.current.ownerDocument.activeElement === actions.current) {
      alert.current?.focus()
    }
  }, [error])
  return {
    pending: () => actions.current?.focus(),
    actions: { ref: actions, role: 'group', 'aria-label': 'Keeper 생성', tabIndex: -1 },
    alert: { ref: alert, role: 'alert', tabIndex: -1 },
  }
}
