import { useId, useLayoutEffect, useRef, useState, type ChangeEvent, type KeyboardEvent } from 'react'
import { html } from '../../lib/html'
import { isJsonRecord } from '../../lib/wire-decode'
import { callOperator, currentAdmin } from './addon-operator'
import type { CheckPointer, Comparison } from './addon-workshop-evidence'
import type { QuestionTarget } from './addon-workshop-request'
import { MAX_PREVIEW_BASE64 } from './addon-workshop-model'

type Side = 'previous' | 'current'
interface Source { readonly side: Side; readonly key: string; readonly viewport: string }
export type ReadFrame = (source: Source, signal: AbortSignal) => Promise<string | null>

// Local preview budgets only. Allow up to a 4 MiB worker reply for one base64
// string, and use MASC's document PNG dimensions (lib/masc_tui/term/graphics.ml).
const MAX_FRAME_EDGE = 4096
const MAX_FRAME_PIXELS = 4 * 1024 * 1024

// Check the static PNG envelope, leaving pixel decoding to <img> and its onError.
function frameBytes(binary: string, viewport: string) {
  // PNG signature, then exactly one 13-byte IHDR and its checksum.
  if (binary.length < 33 || !binary.startsWith('\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR')) return null
  const bytes = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i)
  const view = new DataView(bytes.buffer)
  const width = view.getUint32(16), height = view.getUint32(20)
  if (!width || !height || width > MAX_FRAME_EDGE || height > MAX_FRAME_EDGE ||
    width * height > MAX_FRAME_PIXELS || width + 'x' + height !== viewport) return null
  let hasData = false
  // Each chunk adds 12 bytes for length, type and checksum. Exclude animated
  // PNGs so a single reported viewport cannot expand into many frames.
  for (let offset = 33; offset + 12 <= binary.length;) {
    const length = view.getUint32(offset)
    const kind = binary.slice(offset + 4, offset + 8)
    offset += length + 12
    if (offset > binary.length || kind === 'IHDR' || kind === 'acTL' || kind === 'fcTL' || kind === 'fdAT') return null
    if (kind === 'IDAT' && length) hasData = true
    if (kind === 'IEND') return hasData && !length && offset === binary.length ? bytes : null
  }
  return null
}

/** Use only the image named by the selected report, and never follow an Add-on URL. */
export async function verifiedPng(value: unknown, source: Source): Promise<string | null> {
  if (typeof value !== 'string' || value.length > MAX_PREVIEW_BASE64 || value.length % 4 !== 0 ||
    !value.startsWith('iVBORw0KGgo') || !crypto.subtle) return null
  try {
    const binary = atob(value)
    const bytes = frameBytes(binary, source.viewport)
    if (!bytes || btoa(binary) !== value) return null
    const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))
    if (Array.from(hash, n => n.toString(16).padStart(2, '0')).join('') !== source.key) return null
    return 'data:image/png;base64,' + value
  } catch {
    return null
  }
}

export function readFrame(target: QuestionTarget, run: string, checks: CheckPointer): ReadFrame {
  const { epoch, instance } = target
  const address = { instance_id: instance.instance_id, expected_incarnation: instance.incarnation }
  return async (source, signal) => {
    const { side, viewport, key } = source
    const response = await callOperator(epoch, signal, address, { mode: 'invoke', arguments: {
      tool: 'workshop_checks_v1', arguments: { operation: 'frame', run, expected_revision: checks.revision, side, viewport },
    } })
    if (response?.status !== 'confirmed' || !isJsonRecord(response.result)) return null
    const r = response.result
    if (r.schema !== checks.schema || r.revision !== checks.revision || r.run !== run || r.viewport !== viewport
      || r.side !== side || r.key !== key || r.media_type !== 'image/png') return null
    const data = await verifiedPng(r.data, source)
    return !signal.aborted && currentAdmin(epoch) ? data : null
  }
}

interface Picture extends Source { readonly src: string | null }
function Gallery({ items, read }: { items: readonly Source[]; read: ReadFrame }) {
  const [images, setImages] = useState<Picture[] | null>(null)
  const [selected, select] = useState<Side | 'overlay'>('current')
  const [boundary, move] = useState(50)
  const [original, enlarge] = useState(false)
  const dialog = useRef<HTMLDialogElement>(null)
  useLayoutEffect(() => {
    const controller = new AbortController()
    const images = items.map(async item => ({ ...item, src: await read(item, controller.signal).catch(() => null) }))
    void Promise.all(images).then(pictures => { if (!controller.signal.aborted) setImages(pictures) })
    return () => { controller.abort(); dialog.current?.close?.() }
  }, [])
  if (!images) return html`<p role="status">화면을 확인하고 있어요…</p>`
  const available = images.filter(i => i.src)
  const previous = available.find(i => i.side === 'previous')
  const current = available.find(i => i.side === 'current')
  const overlay = selected === 'overlay' && !!previous && !!current
  const active = (selected === 'previous' ? previous : current) ?? available[0]
  const [width, height] = (active?.viewport ?? '1x1').split('x').map(Number)
  const size = { aspectRatio: width + ' / ' + height,
    width: original ? width : `min(${width}px, calc(70dvh * ${width} / ${height}))` }
  const title = (item: Source) => (item.side === 'previous' ? '이전' : '최근') + ' · ' + item.viewport.replace('x', ' × ')
  const broken = (side: Side) => setImages(rows => rows && rows.map(i => i.side === side ? { ...i, src: null } : i))
  return html`
    <div className="wc-pair wc-shots">
      ${images.map(image => image.src ? html`
        <button type="button" key=${image.side} onClick=${() => { select(image.side); move(50); enlarge(false); dialog.current?.showModal() }}
          aria-label=${title(image) + ' 확대'}>
          <img src=${image.src} alt=${title(image) + ' 정지 화면'} onError=${() => broken(image.side)} />
          <span>${title(image)} · 확대</span>
        </button>`
        : html`<p key=${image.side} role="status">${title(image)} 화면을 확인하지 못했어요. 접었다가 다시 열어 보세요.</p>`)}
    </div>
    <dialog className="wc-zoom" ref=${dialog} aria-label="검사 화면 확대"
      onKeyDown=${(event: KeyboardEvent<HTMLDialogElement>) => event.stopPropagation()}>
      <div className="wc-line">
        <div className="lw-switch" role="group" aria-label="비교할 초안">
          ${available.map(i => html`
            <button key=${i.side} type="button" aria-pressed=${!overlay && active?.side === i.side}
              onClick=${() => select(i.side)}>${i.side === 'previous' ? '이전' : '최근'}</button>`)}
          ${previous && current && html`<button type="button" aria-pressed=${overlay}
            onClick=${() => { enlarge(false); select('overlay') }}>겹쳐 보기</button>`}
        </div>
        <button type="button" className="btn-ghost" onClick=${() => dialog.current?.close()}>닫기</button>
      </div>
      ${active?.src ? html`
        <div className="wc-scroll" data-original=${original} tabIndex=${original ? 0 : undefined}
          role="group" aria-label="정지 화면">
          <div className="wc-photo" style=${size}>
            <img src=${active.src} alt=${title(active) + ' 정지 화면'}
              style=${overlay ? { clipPath: 'inset(0 0 0 ' + boundary + '%)' } : undefined}
              onError=${() => broken(active.side)} />
            ${overlay && html`
              <img className="wc-earlier" src=${previous.src} alt=${title(previous) + ' 정지 화면'}
                style=${{ clipPath: 'inset(0 ' + (100 - boundary) + '% 0 0)' }} onError=${() => broken('previous')} />
              <span className="wc-boundary" style=${{ left: boundary + '%' }} aria-hidden="true"></span>
              <input type="range" min="0" max="100" value=${boundary} aria-label="이전과 최근 화면의 경계"
                aria-valuetext=${'이전 ' + boundary + '%, 최근 ' + (100 - boundary) + '%'}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => move(e.currentTarget.valueAsNumber)} />`}
          </div>
        </div>
        <div className="wc-line wc-caption">
          ${overlay
            ? html`<b>왼쪽 이전</b><span>경계를 좌우로 움직여 보세요</span><b>오른쪽 최근</b>`
            : html`<span>${title(active)}</span>
                <button type="button" className="btn-ghost" onClick=${() => enlarge(!original)}>
                  ${original ? '한 화면에 맞추기' : '원본 크기'}</button>`}
        </div>` : html`<p role="status">화면을 불러올 수 없어요.</p>`}
    </dialog>
  `
}

export function DraftFrames({ report, viewport, read }: { report: Comparison; viewport: string; read: ReadFrame }) {
  const [open, show] = useState(false)
  const id = useId()
  const items = (['previous', 'current'] as const).flatMap(side => {
    const key = report[side]?.frames?.[viewport]
    return key ? [{ side, key, viewport }] : []
  })
  if (!items.length) return null
  return html`<div className="wc-gallery">
    <button type="button" className="btn-ghost" aria-expanded=${open} aria-controls=${id} onClick=${() => show(!open)}>
      ${open ? '검사 화면 접기' : items.length === 2 ? '검사 화면 비교' : '검사 화면 보기'}
    </button>
    <div hidden=${!open} id=${id}>
      ${open && html`
        <small>검사 중 저장한 정지 화면입니다. 조작 중 겹침이 생긴 순간과 다를 수 있어요.</small>
        <${Gallery} key=${JSON.stringify(items)} items=${items} read=${read} />
      `}
    </div>
  </div>`
}
