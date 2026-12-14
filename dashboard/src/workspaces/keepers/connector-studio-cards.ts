import { useState } from 'react'
import { ChevronDown, ExternalLink, Image as ImageIcon, Music2 } from 'lucide-react'
import { html } from '../../lib/html'
import type { ConnectorItem, DesignLayout } from './connector-model'
import type { Recording } from './connector-recordings'
import './connector-studio-cards.css'

export function Artwork({ src, label, poster = false }: {
  readonly src?: string
  readonly label: string
  readonly poster?: boolean
}) {
  const [requested, request] = useState<string>()
  const [failed, fail] = useState<string>()
  const [expanded, expand] = useState(false)
  if (!src || failed === src) return html`<span className="cs-cover" data-poster=${poster}>
    ${src ? html`<small role="status">이미지 없음</small>` : html`<${Music2} size=${19} aria-hidden="true" />`}
  </span>`
  if (!src.startsWith('data:') && requested !== src) return html`
    <button type="button" className="cs-cover" data-poster=${poster} title=${new URL(src).hostname + '에서 불러오기'}
      onClick=${() => request(src)} aria-label=${label + ' 불러오기'}>
      <${ImageIcon} size=${17} aria-hidden="true" /><small>${poster ? '썸네일 보기' : '표지 보기'}</small>
    </button>`
  return html`<button type="button" className="cs-cover" data-poster=${poster} aria-expanded=${expanded}
    aria-label=${label + (expanded ? ' 작게 보기' : ' 크게 보기')} onClick=${() => expand(!expanded)}>
    <img src=${src} alt=${label} decoding="async" loading="lazy" referrerPolicy="no-referrer"
      onError=${() => fail(src)} />
  </button>`
}

function title(text: string, href?: string | null) {
  return href ? html`<a href=${href} title=${href} target="_blank" rel="noopener noreferrer">
    <bdi>${text}</bdi><${ExternalLink} size=${11} aria-hidden="true" />
  </a>` : html`<bdi>${text}</bdi>`
}

export function RecordingRow({ item, recording, index }: {
  readonly item: ConnectorItem
  readonly recording: Recording
  readonly index: number
}) {
  const [open, toggle] = useState(false)
  const { album, show, status, duration, released, type } = item.metadata
  const { artists, artwork, track, disc, explicit, albumHref, genres } = recording
  const extra = !!(track || disc || genres?.length)
  return html`
    <li className="cs-track">
      <span className="cs-number tnum" aria-hidden="true">${recording.position ?? index + 1}</span>
      <${Artwork} key=${artwork} src=${artwork} label=${(album ?? item.title) + ' 표지'} />
      <div className="cs-info">
        <strong>${title(item.title, item.href)}</strong>
        <div>
          ${explicit && html`<abbr title="Explicit" aria-label="Explicit">E</abbr>`}
          ${type && html`<small>${type}</small>`}
          ${artists.map((artist, i) => html`<span key=${i}>${i > 0 ? ', ' : ''}${title(artist.name, artist.href)}</span>`)}
          ${status && html`<small>${status}</small>`}
        </div>
      </div>
      <div className="cs-album">
        ${(album || show) && title(album ?? show!, albumHref)}
        ${released && html`<small className="tnum">${released}</small>`}
      </div>
      <div className="cs-length">
        ${duration && html`<span className="tnum">${duration}</span>`}
        ${extra && html`<button type="button" aria-label=${item.title + ' 곡 정보'}
          aria-expanded=${open} onClick=${() => toggle(!open)}>
          <${ChevronDown} size=${15} aria-hidden="true" />
        </button>`}
      </div>
      ${open && extra && html`<div className="cs-extra">
        ${disc && html`<span>디스크 ${disc}</span>`}
        ${track && html`<span>트랙 ${track}</span>`}
        ${genres?.map((genre, i) => html`<span key=${i}><bdi>${genre}</bdi></span>`)}
      </div>`}
    </li>
  `
}

export function FrameDiagram({ title, layout }: { readonly title: string; readonly layout: DesignLayout }) {
  const [selection, setSelection] = useState<string>()
  const picked = selection === undefined ? undefined : layout.layers.find(layer => layer.key === selection)
  if (selection !== undefined && !picked) setSelection(undefined)
  return html`
    <figure className="connector-layout cs-frame">
      <div className="cs-board">
        <svg role="img" aria-label=${title + ' 단색 레이어 배치'} viewBox=${`0 0 ${layout.width} ${layout.height}`}>
          ${layout.layers.map(({ key, label, ...rect }, i) => html`<rect key=${key} ...${rect}>
            <title>${label ?? '레이어 ' + (i + 1)}</title>
          </rect>`)}
          ${picked && html`<rect x=${picked.x} y=${picked.y} width=${picked.width} height=${picked.height}
            vectorEffect="non-scaling-stroke" stroke="var(--info-fg)" strokeWidth=${2} fill="none" />`}
        </svg>
      </div>
      <figcaption>
        <strong>단색 레이어 배치 · ${layout.layers.length}개</strong>
        <div role="group" aria-label="레이어 선택">
          ${layout.layers.map((layer, i) => html`<button type="button" key=${layer.key}
            aria-pressed=${picked === layer} onClick=${() => setSelection(picked === layer ? undefined : layer.key)}>
            <i style=${{ backgroundColor: layer.fill, opacity: layer.opacity }} aria-hidden="true"></i>
            <bdi>${layer.label ?? '레이어 ' + (i + 1)}</bdi>
            <small className="mono">${layer.fill}</small>
          </button>`)}
        </div>
        ${picked && html`<div className="cs-coordinates tnum" role="status">
          <span>X ${picked.x} · Y ${picked.y}</span><span>${picked.width} × ${picked.height} px</span>
          <span>레이어 불투명도 ${Number((100 * picked.opacity).toFixed(2))}%</span>
        </div>`}
      </figcaption>
    </figure>
  `
}
