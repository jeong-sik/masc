import { useState } from 'react'
import { Maximize2 } from 'lucide-react'
import { html } from '../../lib/html'
import { MediaLightbox } from '../../components/common/media-lightbox'
import type { ImageResult, InlineImage } from './connector-model'

function Thumbnail({ image, show }: { readonly image: InlineImage; readonly show: () => void }) {
  const [size, setSize] = useState<{ src: string; dimensions: string | null } | null>(null)
  const current = size?.src === image.src ? size : null
  const failed = current?.dimensions === null
  return html`
    <button type="button" className="connector-thumb" onClick=${show} disabled=${failed}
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

export function ConnectorGallery({ images }: Pick<ImageResult, 'images'>) {
  const [selection, setSelection] = useState<{ index: number; src: string } | null>(null)
  const select = (index: number) => {
    const image = images[index]
    setSelection(image ? { index, src: image.src } : null)
  }
  const current = selection && images[selection.index]
  return html`
    <div className="connector-gallery" role="group" aria-label=${`이미지 ${images.length}장`}>
      ${images.map((image, i) => html`<${Thumbnail} key=${i} image=${image} show=${() => select(i)} />`)}
    </div>
    ${current && selection && selection.src === current.src && html`
      <${MediaLightbox} title=${current.title} subtitle=${current.mime}
        gallery=${{ index: selection.index, count: images.length, select }}
        content=${{ kind: 'image', src: current.src, alt: current.title }}
        onClose=${() => setSelection(null)} />
    `}
  `
}
