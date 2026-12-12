import { useState } from 'react'
import { Maximize2 } from 'lucide-react'
import { html } from '../../lib/html'
import { previewTrigger } from '../../components/primitives/chat-preview-modal'
import { MediaLightbox } from '../../components/common/media-lightbox'
import type { ImageResult, InlineImage } from './connector-model'

// Object URLs identify individual retained images. Several inline slides
// may legitimately have identical data URLs and still need separate state.
function imageKey(image: InlineImage) {
  return image.src.startsWith('blob:') ? image.src : undefined
}

function Thumbnail({ image, show }: { readonly image: InlineImage; readonly show: () => void }) {
  const [size, setSize] = useState<{ src: string; dimensions: string | null } | null>(null)
  const current = size?.src === image.src ? size : null
  const failed = current?.dimensions === null
  return html`
    <button type="button" className="connector-thumb" ...${previewTrigger(show)} disabled=${failed}
      aria-label=${`${image.title} 크게 보기`}>
      ${failed
        ? html`<span role="status">이미지를 표시할 수 없습니다.</span>`
        : html`<img src=${image.src} alt=${image.title} loading="lazy" decoding="async"
            onError=${() => setSize({ src: image.src, dimensions: null })}
            onLoad=${(e: { currentTarget: HTMLImageElement }) => {
              const { naturalWidth, naturalHeight } = e.currentTarget
              setSize({ src: image.src, dimensions: `${naturalWidth} × ${naturalHeight}` })
            }} />`}
      <span>
        <bdi>${image.title}</bdi>
        <small className="tnum">${current?.dimensions}</small>
        ${!failed && html`<${Maximize2} size=${14} aria-hidden="true" />`}
      </span>
    </button>
  `
}

export function ConnectorGallery({ images, onOpenChange }: Pick<ImageResult, 'images'> & {
  readonly onOpenChange?: (open: boolean) => void
}) {
  const [selection, setSelection] = useState<{ index: number; src: string } | null>(null)
  const select = (index: number) => {
    const image = images[index]
    setSelection(image ? { index, src: image.src } : null)
    onOpenChange?.(!!image)
  }
  // A slower image can arrive before the selected item in source order.
  // Keep the open viewer and its return focus on the same object URL.
  const index = selection === null ? -1 : images[selection.index]?.src === selection.src
    ? selection.index : images.findIndex(image => image.src === selection.src)
  const current = images[index]
  return html`
    <div className="connector-gallery" role="group" aria-label=${`이미지 ${images.length}장`}>
      ${images.map((image, i) => html`<${Thumbnail} key=${imageKey(image) ?? i} image=${image} show=${() => select(i)} />`)}
    </div>
    ${current && html`
      <${MediaLightbox} title=${current.title} subtitle=${current.mime}
        gallery=${{ index, count: images.length, select }}
        content=${{ kind: 'image', imageKey: imageKey(current), src: current.src, alt: current.title }}
        onClose=${() => { setSelection(null); onOpenChange?.(false) }} />
    `}
  `
}
