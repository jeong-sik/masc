/**
 * Shared `<AttachmentGallery>` for rendering user, tool, and model-generated
 * attachments inline across Keeper Chat and Board posts/comments.
 *
 * Delegates non-image media cards to `attachment-cards.ts` and renders 9-format
 * documents (PDF, HWP, HWPX, DOC, DOCX, XLS, XLSX, PPT, PPTX) with lazy
 * `<DocumentPreviewCard>` + app-level `<DocumentPageViewerModal>` (falling back
 * to `<DocumentAttachmentCard>` for other binaries or custom `renderDocumentPreview`).
 */

import { html } from '../../lib/html'
import { useState, type ReactNode } from 'react'
import {
  dedupeAttachments,
  documentFormatOfFilename,
  documentFormatOfMime,
  type AttachmentRef,
} from '../../api/attachments'
import { currentSessionEpoch } from '../../core/auth'
import { isWorkspaceRasterMime } from '../../lib/keeper-media'
import { DocumentPreviewCard, type DocumentPreviewCardProps } from '../../workspaces/knowledge/document-page-viewer'
import type { PublishEditedCopy } from '../../workspaces/knowledge/hwp-editor-modal'
import { WorkspaceChatImage } from '../chat/workspace-image'
import {
  AudioAttachmentCard,
  DocumentAttachmentCard,
  MidiAttachmentCard,
  VideoAttachmentCard,
} from './attachment-cards'
import { isMidiMimeType } from './validation'

export interface AttachmentGalleryProps {
  readonly attachments: readonly AttachmentRef[]
  readonly workspaceEpoch?: number
  readonly compact?: boolean
  /** Posts an edited copy of a document where the gallery stands. */
  readonly publishEdited?: PublishEditedCopy
  readonly hwpStudioUrl?: string
  readonly onImportedDraft?: DocumentPreviewCardProps['onImportedDraft']
  readonly onHwpSaved?: DocumentPreviewCardProps['onHwpSaved']
  readonly renderDocumentPreview?: (attachment: AttachmentRef) => ReactNode
}

export function AttachmentGallery({
  attachments,
  workspaceEpoch = currentSessionEpoch(),
  compact = false,
  publishEdited,
  hwpStudioUrl,
  onImportedDraft,
  onHwpSaved,
  renderDocumentPreview,
}: AttachmentGalleryProps) {
  const [selected, setSelected] = useState<{ id: string; epoch: number } | null>(null)
  const unique = dedupeAttachments(attachments)
  if (unique.length === 0) return null

  const images = unique.filter((a) => a.kind === 'image' || isWorkspaceRasterMime(a.mime_type))
  const select = (index: number) => {
    const image = images[index]
    setSelected(image ? { id: image.attachment_id || image.url, epoch: workspaceEpoch } : null)
  }
  const others = unique.filter((a) => a.kind !== 'image' && !isWorkspaceRasterMime(a.mime_type))

  return html`
    <div className=${`att-gallery${compact ? ' att-gallery--compact' : ''}`} data-testid="attachment-gallery">
      ${images.length > 0 && html`
        <div className=${`att-image-grid${images.length === 1 ? ' att-image-grid--single' : ''}`}>
          ${images.map((att, index) => html`
            <${WorkspaceChatImage}
              key=${att.attachment_id || att.url}
              path=${att.url}
              gallery=${images.length > 1 ? {
                count: images.length, index, select,
                open: selected?.epoch === workspaceEpoch && selected.id === (att.attachment_id || att.url),
              } : undefined}
              caption=${att.caption ?? undefined}
              attachment=${att}
              workspaceEpoch=${workspaceEpoch}
              compact=${compact}
            />
          `)}
        </div>
      `}
      ${others.length > 0 && html`
        <div className="att-nonimage-list">
          ${others.map((att) => {
            const key = att.attachment_id || att.url
            if (isMidiMimeType(att.mime_type, att.filename)) {
              return html`<${MidiAttachmentCard} key=${key} attachment=${att} workspaceEpoch=${workspaceEpoch} />`
            }
            if (att.kind === 'audio' || att.mime_type.toLowerCase().startsWith('audio/')) {
              return html`<${AudioAttachmentCard} key=${key} attachment=${att} workspaceEpoch=${workspaceEpoch} />`
            }
            if (att.kind === 'video' || att.mime_type.toLowerCase().startsWith('video/')) {
              return html`<${VideoAttachmentCard} key=${key} attachment=${att} workspaceEpoch=${workspaceEpoch} />`
            }
            if (
              !renderDocumentPreview
              && (documentFormatOfMime(att.mime_type) !== null || documentFormatOfFilename(att.filename) !== null)
            ) {
              return html`
                <${DocumentPreviewCard}
                  key=${key}
                  attachment=${att}
                  publishEdited=${publishEdited}
                  hwpStudioUrl=${hwpStudioUrl}
                  onImportedDraft=${onImportedDraft}
                  onHwpSaved=${onHwpSaved}
                />
              `
            }
            return html`
              <${DocumentAttachmentCard}
                key=${key}
                attachment=${att}
                renderPreview=${renderDocumentPreview}
              />
            `
          })}
        </div>
      `}
    </div>
  `
}
