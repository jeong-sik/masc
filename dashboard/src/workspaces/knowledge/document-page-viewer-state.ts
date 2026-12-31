/**
 * App-shell signal state and single unified `<DocumentPageViewerHost>` for the
 * 9-format Document Page Viewer modal.
 *
 * The app shell mounts the modal host and imports the viewer on demand.
 * The attachment gallery also loads that module to show preview cards.
 */

import { signal } from '@preact/signals-react'
import { html } from '../../lib/html'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { type ReactElement, useEffect } from 'react'
import type { AttachmentRef } from '../../api/attachments'
import { sessionEpoch } from '../../core/auth'
import { ShellPart } from '../../shell/shell-part'

export const activeDocumentViewer = signal<AttachmentRef | null>(null)

export function openDocumentPageViewer(attachment: AttachmentRef): void {
  activeDocumentViewer.value = attachment
}

export function closeDocumentPageViewer(): void {
  activeDocumentViewer.value = null
}

const documentPageViewer = createPreloadableLazy(async () => (await import('./document-page-viewer')).DocumentPageViewerModal)

export function DocumentPageViewerHost({
  fetchImpl,
}: {
  readonly fetchImpl?: typeof fetch
} = {}): ReactElement | null {
  const current = activeDocumentViewer.value
  useEffect(() => {
    let lastEpoch = sessionEpoch.peek()
    return sessionEpoch.subscribe((next) => {
      if (next !== lastEpoch) {
        lastEpoch = next
        closeDocumentPageViewer()
      }
    })
  }, [])
  if (!current) return null
  return html`
    <${ShellPart} name="문서 보기" onFail=${closeDocumentPageViewer}>
      <${documentPageViewer.Component}
        key=${current.attachment_id}
        attachment=${current}
        onClose=${closeDocumentPageViewer}
        fetchImpl=${fetchImpl}
      />
    <//>
  `
}
