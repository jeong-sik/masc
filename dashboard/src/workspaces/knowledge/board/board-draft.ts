/** A post or comment being written, including its attachments. */

import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import {
  attachmentsBlockSend,
  readyAttachmentsOf,
  revokeComposerPreviews,
  type ComposerAttachmentItem,
} from '../../../components/attachments'

/** A write owns the revision it was sent from. Editing and undoing, reopening
 * the form or picking a reply target again all start a new revision. Closing
 * the form alone still lets an accepted post clear its own draft. */
export function useBoardDraft<T>(initial: T, {
  open = true,
  replyTo = null,
}: { readonly open?: boolean; readonly replyTo?: object | null }) {
  const [draft, setDraft] = useState(initial)
  const files = useDraftAttachments(open)
  const revision = useRef<symbol | null>(null)
  useLayoutEffect(() => {
    if (open) revision.current = Symbol()
  }, [open, draft, files.items, replyTo])
  return { draft, setDraft, files, revision }
}

function useDraftAttachments(open: boolean) {
  const [items, setItems] = useState<readonly ComposerAttachmentItem[]>([])
  const latest = useRef(items)
  latest.current = items
  useEffect(() => () => revokeComposerPreviews(latest.current), [])

  // Hiding a post leaves the draft mounted. The composer aborts its uploads
  // on unmount and reports them as errors. Capture their ids before that
  // cleanup so only those files leave the draft, even if an answer is late.
  useLayoutEffect(() => {
    if (open) return
    const cancelled = items.filter((item) => item.status === 'uploading')
    if (cancelled.length === 0) return
    const ids = new Set(cancelled.map((item) => item.localId))
    revokeComposerPreviews(cancelled)
    setItems((current) => current.filter((item) => !ids.has(item.localId)))
  }, [open, items])

  return {
    items,
    setItems,
    blocked: attachmentsBlockSend(items),
    ids: readyAttachmentsOf(items).map((file) => file.attachment_id),
    clear: () => {
      revokeComposerPreviews(latest.current)
      setItems([])
    },
  }
}
