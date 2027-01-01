import { decodeAttachmentRef, type AttachmentRef } from '../../api/attachments'
import { extractAttachmentIdFromPath, isWorkspaceAttachmentId } from '../../lib/keeper-media'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import type { QueuedDraft } from './types'

const unavailable: QueuedDraft = { kind: 'unavailable' }

// A queue row can be inspected and cancelled even when another client's
// message cannot be represented by a single text box and its file chips.
export function queuedDraft(input: Record<string, unknown>): QueuedDraft {
  const { attachments = [], user_blocks: blocks = [], reply_mode: mode } = input
  if ((input.schema !== undefined && input.schema !== 'masc.keeper_chat_operation.input.v1')
    || !Array.isArray(attachments) || !Array.isArray(blocks)
    || (mode !== undefined && mode !== 'side_question')
    || (mode === 'side_question' && input.turn_instructions != null)) return unavailable

  const files = new Map<string, AttachmentRef>()
  for (const file of attachments) {
    if (!isRecord(file)) return unavailable
    const ref = decodeAttachmentRef(file)
    if (!ref || !isWorkspaceAttachmentId(ref.attachment_id) || ref.id !== ref.attachment_id
      || extractAttachmentIdFromPath(ref.url) !== ref.id || files.has(ref.id)
      || (file.data !== undefined && extractAttachmentIdFromPath(file.data) !== ref.id)
      || (file.id !== undefined && file.id !== ref.id)
      || (file.attachment_id !== undefined && file.attachment_id !== ref.id)) return unavailable
    files.set(ref.id, ref)
  }

  const ordered: AttachmentRef[] = []
  let hasText = false
  for (const block of blocks) {
    if (!isRecord(block)) return unavailable
    switch (block.type) {
      case 'text':
        // A dashboard message has at most one text block preceding the files.
        if (hasText || ordered.length > 0 || !isNonBlank(block.text) || block.text !== input.message) return unavailable
        hasText = true
        break
      case 'image':
      case 'document':
      case 'audio':
      case 'attachment': {
        // URL/file-id references from another client cannot become local files.
        const id = block.attachment_id
        if (!isWorkspaceAttachmentId(id) || block.url != null || block.file_id != null) return unavailable
        const ref = files.get(id)
        if (!ref) return unavailable
        ordered.push(ref)
        files.delete(id)
        break
      }
      default: return unavailable
    }
  }
  if (blocks.length && files.size) return unavailable
  const recovered = blocks.length ? ordered : [...files.values()]
  if (mode === 'side_question' && recovered.length === 0) return { kind: 'side_question' }
  // A media-only block list has no authored text. The top-level message
  // can be a display label or a separate caption from another client.
  return { kind: !hasText && ordered.length > 0 ? 'files' : 'composer', attachments: recovered }
}
