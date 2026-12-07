/**
 * App-shell signal state and single unified `<DocumentPageViewerHost>` for the
 * 9-format Document Page Viewer modal.
 *
 * The app shell mounts the modal host and imports the viewer on demand.
 * The attachment gallery also loads that module to show preview cards.
 */

import { signal } from '@preact/signals-react'
import { html, lazy } from '../../lib/html'
import { type ReactElement, Suspense, useEffect } from 'react'
import type { AttachmentRef } from '../../api/attachments'
import { sessionEpoch } from '../../core/auth'

export const activeDocumentViewer = signal<AttachmentRef | null>(null)

export function openDocumentPageViewer(attachment: AttachmentRef): void {
  activeDocumentViewer.value = attachment
}

export function closeDocumentPageViewer(): void {
  activeDocumentViewer.value = null
}

const LazyDocumentPageViewerModal = lazy(async () => ({
  default: (await import('./document-page-viewer')).DocumentPageViewerModal,
}))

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
    <${Suspense} fallback=${null}>
      <${LazyDocumentPageViewerModal}
        attachment=${current}
        onClose=${closeDocumentPageViewer}
        fetchImpl=${fetchImpl}
      />
    <//>
  `
}
