import { useCallback, useRef } from 'react'
import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import type { PictureId } from '../../lib/picture-names'

export interface ChatMark {
  readonly ref?: (node: HTMLElement | null) => void
  readonly tabIndex: -1
  readonly 'data-chat-landmark'?: true
}

export interface ChatShortcuts {
  readonly jump: { readonly label: string; readonly go: () => void } | null
  /** Only the topic and its availability reach the gallery. */
  readonly describe: (id: PictureId) => { readonly label: string; readonly available: boolean } | null
}

// Keep the previously focused row focusable when a newer row becomes the
// destination. No row enters the Tab sequence.
const resting: ChatMark = { tabIndex: -1 }

export interface ChatLandmarkOptions {
  /** Called right before focusing and scrolling the DOM node, e.g. to scroll a virtualized list to the target index. */
  readonly beforeScroll?: () => void
}

/** Move only on request. A new message may move the mark, never the reader. */
export function useChatLandmark<T>(
  picture: PictureId | null,
  locate: (id: PictureId) => { readonly label: BilingualCopy; readonly target: T | undefined } | null,
  onJump?: () => void,
  options?: ChatLandmarkOptions,
) {
  const found = picture && locate(picture)
  const anchor = useRef<HTMLElement | null>(null)
  const beforeScrollRef = useRef(options?.beforeScroll)
  beforeScrollRef.current = options?.beforeScroll
  const attach = useCallback((node: HTMLElement | null) => { anchor.current = node }, [])
  const go = useCallback(() => {
    beforeScrollRef.current?.()
    const row = anchor.current
    if (!row?.isConnected) return
    row.focus({ preventScroll: true })
    row.scrollIntoView?.({ block: 'nearest', inline: 'nearest', behavior: 'instant' })
    // Update follow mode before the next streamed fragment, even when the
    // browser hasn't dispatched the scroll event for this jump yet.
    onJump?.()
  }, [onJump])
  const mark = (target: T): ChatMark => found?.target !== undefined && found.target === target
    ? { ...resting, ref: attach, 'data-chat-landmark': true }
    : resting
  const shortcuts: ChatShortcuts = {
    jump: found?.target !== undefined ? { label: resolveCopy(found.label), go } : null,
    describe(id) {
      const topic = id === picture ? found : locate(id)
      return topic && { label: resolveCopy(topic.label), available: topic.target !== undefined }
    },
  }
  return { mark, shortcuts, target: found?.target }
}
