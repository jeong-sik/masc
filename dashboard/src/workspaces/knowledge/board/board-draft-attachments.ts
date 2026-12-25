/** The files of a post or a comment that is being written. */

import { useEffect, useRef, useState } from 'react'
import {
  hasFailedAttachments,
  hasUploadingAttachments,
  readyAttachmentsOf,
  revokeComposerPreviews,
  type ComposerAttachmentItem,
} from '../../../components/attachments'

export function useDraftAttachments() {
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
