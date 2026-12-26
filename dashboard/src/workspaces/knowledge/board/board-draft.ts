/** A post or comment being written, including its attachments. */

import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import {
  hasFailedAttachments,
  hasUploadingAttachments,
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
  const files = useDraftAttachments()
  const revision = useRef<symbol | null>(null)
  useLayoutEffect(() => {
    if (open) revision.current = Symbol()
  }, [open, draft, files.items, replyTo])
  return { draft, setDraft, files, revision }
}

function useDraftAttachments() {
  const [items, setItems] = useState<readonly ComposerAttachmentItem[]>([])
  const latest = useRef(items)
  latest.current = items
  useEffect(() => () => revokeComposerPreviews(latest.current), [])

  const blocked = hasUploadingAttachments(items) ? '첨부 파일 업로드가 끝난 뒤 보내세요.'
    : hasFailedAttachments(items) ? '업로드에 실패한 첨부 파일을 재시도하거나 뺀 뒤 보내세요.'
      : null
  return {
    items,
    setItems,
    /** Why the draft cannot be sent yet. */
    blocked,
    ids: readyAttachmentsOf(items).map((file) => file.attachment_id),
    clear: () => {
      revokeComposerPreviews(latest.current)
      setItems([])
    },
  }
}
