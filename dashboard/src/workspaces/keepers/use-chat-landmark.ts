import { useCallback, useRef } from 'react'

export interface ChatMark {
  readonly ref: (node: HTMLElement | null) => void
  readonly tabIndex: -1
  readonly 'data-chat-landmark': true
}

export interface ChatJump {
  readonly label: string
  readonly go: () => void
}

/** Move only on request. A new message may move the mark, never the reader. */
export function useChatLandmark<T>(found: { readonly label: string; readonly target: T } | null) {
  const anchor = useRef<HTMLElement | null>(null)
  const attach = useCallback((node: HTMLElement | null) => { anchor.current = node }, [])
  const go = useCallback(() => {
    const row = anchor.current
    if (!row?.isConnected) return
    row.focus({ preventScroll: true })
    row.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' })
  }, [])
  const mark = (target: T): ChatMark | undefined => found?.target === target
    ? { ref: attach, tabIndex: -1, 'data-chat-landmark': true }
    : undefined
  return { mark, jump: found ? { label: found.label, go } : null }
}
