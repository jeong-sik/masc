import { useCallback, useRef } from 'react'

export interface ChatMark {
  readonly ref?: (node: HTMLElement | null) => void
  readonly tabIndex: -1
  readonly 'data-chat-landmark'?: true
}

export interface ChatJump {
  readonly label: string
  readonly go: () => void
}

// Keep the previously focused row focusable when a newer row becomes the
// destination. No row enters the Tab sequence.
const resting: ChatMark = { tabIndex: -1 }

/** Move only on request. A new message may move the mark, never the reader. */
export function useChatLandmark<T>(
  found: { readonly label: string; readonly target: T } | null,
  onJump?: () => void,
) {
  const anchor = useRef<HTMLElement | null>(null)
  const attach = useCallback((node: HTMLElement | null) => { anchor.current = node }, [])
  const go = useCallback(() => {
    const row = anchor.current
    if (!row?.isConnected) return
    row.focus({ preventScroll: true })
    row.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' })
    // Update follow mode before the next streamed fragment, even when the
    // browser hasn't dispatched the scroll event for this jump yet.
    onJump?.()
  }, [onJump])
  const mark = (target: T): ChatMark => found?.target === target
    ? { ...resting, ref: attach, 'data-chat-landmark': true }
    : resting
  return { mark, jump: found ? { label: found.label, go } : null }
}
