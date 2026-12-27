import { useEffect, useRef } from 'react'

/** Keep the rack inert while a sheet is open and restore focus on close. */
export function useDialogWhileMounted(focusAfter: () => HTMLElement | null) {
  const dialogRef = useRef<HTMLDialogElement>(null)
  const focusAfterRef = useRef(focusAfter)
  focusAfterRef.current = focusAfter
  useEffect(() => {
    const dialog = dialogRef.current
    if (dialog === null) return
    dialog.showModal()
    return () => {
      dialog.close()
      if (document.activeElement === document.body) focusAfterRef.current()?.focus({ preventScroll: true })
    }
  }, [])
  return dialogRef
}
