/**
 * App-shell signal state and single unified `<DocumentPageViewerHost>` for the
 * 9-format Document Page Viewer modal.
 *
 * Kept separate from `document-page-viewer.ts` so `src/app.ts` mounts the
 * single global modal host without eagerly pulling the viewer component or CSS
 * into the initial entry chunk until a user opens a document.
 */

import { signal } from '@preact/signals'
import { html } from 'htm/preact'
import type { VNode } from 'preact'
import { lazy, Suspense } from 'preact/compat'
import { useEffect } from 'preact/hooks'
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
} = {}): VNode | null {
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
