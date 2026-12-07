// Link preview card hydration for `markdown-renderer.ts`. The chat renderer
// emits an inert slot holding the plain link for a line that is one bare URL;
// this module asks the server for the page's title, description and image and
// mounts a small card in the slot. A failed fetch leaves the plain link, and
// cleanup puts the plain link back so hydrating the same slot again is safe.
//
// The image is read by the browser from the site directly (lazy, no referrer),
// so opening a chat that shows a card contacts that site's image host.

import { html } from '../../lib/html'
import { render as preactRender } from 'preact'
import type { JSX } from 'preact'
import { isHttpUrl, loadLinkPreview, type LinkPreview } from '../../api/link-previews'

function dropBrokenImage(event: JSX.TargetedEvent<HTMLImageElement>) {
  event.currentTarget.closest('.masc-link-preview-media')?.remove()
}

export function LinkPreviewCard({ preview }: { preview: LinkPreview }) {
  const site = preview.site_name?.trim() ?? ''
  const title = preview.title?.trim() || site || preview.url
  const description = preview.description?.trim() ?? ''
  const image = preview.image_url?.trim() ?? ''
  return html`
    <a className="masc-link-preview" href=${preview.url} target="_blank" rel="noopener noreferrer">
      <span className="masc-link-preview-text">
        ${site && html`<span className="masc-link-preview-site">${site}</span>`}
        <span className="masc-link-preview-title">${title}</span>
        ${description && html`<span className="masc-link-preview-desc">${description}</span>`}
      </span>
      ${image && isHttpUrl(image) && html`
        <span className="masc-link-preview-media">
          <img src=${image} alt="" loading="lazy" decoding="async" referrerPolicy="no-referrer" onError=${dropBrokenImage} />
        </span>
      `}
    </a>
  `
}

export function hydrateLinkPreviewSlots(container: HTMLElement): () => void {
  const slots = Array.from(
    container.querySelectorAll<HTMLElement>('.masc-link-preview-slot[data-masc-link-preview-url]'),
  )
  if (slots.length === 0) return () => undefined

  let disposed = false
  const mounted: Array<{ slot: HTMLElement; fallback: string }> = []
  for (const slot of slots) {
    const url = slot.getAttribute('data-masc-link-preview-url')?.trim() ?? ''
    if (!isHttpUrl(url)) continue
    slot.setAttribute('data-masc-link-preview-state', 'loading')
    void loadLinkPreview(url).then(preview => {
      if (disposed || !slot.isConnected) return
      if (!preview) {
        slot.setAttribute('data-masc-link-preview-state', 'failed')
        return
      }
      mounted.push({ slot, fallback: slot.innerHTML })
      slot.replaceChildren()
      preactRender(html`<${LinkPreviewCard} preview=${preview} />`, slot)
      slot.setAttribute('data-masc-link-preview-state', 'ready')
    })
  }

  return () => {
    disposed = true
    for (const { slot, fallback } of mounted) {
      try {
        preactRender(null, slot)
      } catch {
        // Ignore unmount errors.
      }
      slot.innerHTML = fallback
      slot.setAttribute('data-masc-link-preview-state', 'idle')
    }
  }
}
