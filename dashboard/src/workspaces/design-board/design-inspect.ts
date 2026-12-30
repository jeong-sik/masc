/** What lies at a place: the innermost box, and those around it. A new word is
 *  about the one that is chosen. Looking around changes nothing about a word that was left. */
import { computed, signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import { useEffect, useLayoutEffect, useMemo, useRef, type ReactNode, type Ref } from 'react'
import { html } from '../../lib/html'
import { contrastRatio, type Rgb } from '../../lib/srgb-contrast'
import type { MeasuredElement, Shot, Word } from './design-answers'
import type { Board } from './design-board'
import type { Origin } from './design-by-hand'
import { outerOf, pathTo, smallestAt, type Measurements, type Point } from './design-elements'
import type { Line, Readings } from './design-line'
import { SourceButton } from './design-sources'
import './design-inspect.css'

type Properties =
  | { readonly kind: 'reading' }
  | { readonly kind: 'failed'; readonly reason: string }
  | { readonly kind: 'empty' }
  | {
      readonly kind: 'found'
      readonly path: readonly MeasuredElement[]
      readonly item: MeasuredElement
      /** All that was measured in that picture. */
      readonly measured: Measurements
      readonly line: Line
      readonly fields: Readings['elements']
      choose(item: MeasuredElement): void
    }

export type Inspection = Properties | { readonly kind: 'changed' } | null

/** The box that a word is about. Until somebody picks another, that is the innermost. */
export const aboutIn = (path: readonly MeasuredElement[], { picked }: Pick<Word, 'picked'>) =>
  path.find(({ mark }) => mark === picked) ?? path.at(-1)

/** From the outermost box to the smallest one at a place, or to another one that a word there is about. */
function pathAt(elements: readonly MeasuredElement[], { x, y, picked }: Pick<Word, 'x' | 'y' | 'picked'>) {
  const smallest = smallestAt(elements, { x, y })
  const path = smallest === undefined ? [] : pathTo(elements, smallest)
  const about = elements.find(({ mark }) => mark === picked)
  return about === undefined || path.includes(about) ? path : pathTo(elements, about)
}

const none = signal<Inspection>(null)
const obsolete = signal<Inspection>({ kind: 'changed' })
const reading: Properties = { kind: 'reading' }

export function useInspection(
  { line, elements }: Pick<Board, 'line' | 'elements'>, design: string,
  position: Omit<Word, 'say'> | undefined, shown: string | undefined,
): ReadonlySignal<Inspection> {
  const { draft, frame, x, y, picture, picked } = position ?? {}
  // The same drawing may have been made again since the vote opened.
  const changed = picture !== undefined && picture !== shown
  // An element that is changed by hand stays the chosen one on the next drawing of its page, wherever it lies there.
  const chosen = useMemo(() => signal(picked), [design, draft, frame, x, y, picked])
  const selection = useMemo(() => {
    if (changed || !picture || draft === undefined || frame === undefined || x === undefined || y === undefined) return null
    const fields = { design, draft, frame, picture }
    const measured = elements.of(fields)
    const choose = ({ mark }: MeasuredElement) => { chosen.value = mark }
    const view = computed<Properties>(() => {
      const now = measured.value
      switch (now.kind) {
        case 'unread':
        case 'reading': return reading
        case 'failed': return { kind: 'failed', reason: now.say }
        case 'here': {
          const here = pathAt(now.elements, { x, y, picked }), mark = chosen.value
          const item = mark === undefined ? here.at(-1) : now.elements.find(one => one.mark === mark) ?? here.at(-1)
          if (item === undefined) return { kind: 'empty' }
          const path = here.includes(item) ? here : pathTo(now.elements, item)
          return { kind: 'found', path, item, measured: now, line, fields, choose }
        }
      }
    })
    return { fields, view }
  }, [line, elements, design, draft, frame, picture, x, y, picked, changed, chosen])
  useEffect(() => { if (selection !== null) elements.read(selection.fields) }, [elements, selection])
  return changed ? obsolete : selection?.view ?? none
}

/** Where a box lies on the sheet that its page is drawn on. */
export const boxOn = (shot: Shot, { x, y, width, height }: Pick<MeasuredElement, 'x' | 'y' | 'width' | 'height'>) => ({
  left: `${x / shot.width * 100}%`, top: `${y / shot.height * 100}%`,
  width: `${width / shot.width * 100}%`, height: `${height / shot.height * 100}%`,
})

/** `over` is the one that a press would take. */
export function SelectionBox({ item, shot, over }: { item: MeasuredElement; shot: Shot; over?: boolean }) {
  return html`<span className="db-selection-box" data-over=${over} aria-hidden="true" style=${boxOn(shot, item)}></span>`
}

export function nameOf(item: MeasuredElement) {
  if (item.label) return item.label
  if (item.part) return item.part
  switch (item.tag) {
    case 'main': return '화면'
    case 'header': return '머리말'
    case 'footer': return '바닥글'
    case 'nav': return '메뉴'
    case 'article': return '본문'
    case 'h1': case 'h2': case 'h3': case 'h4': case 'h5': case 'h6': return '제목'
    case 'button': return '버튼'
    case 'a': return '링크'
    case 'img': case 'svg': return '그림'
    default: return item.font ? '글자' : '영역'
  }
}

// The path runs from the outermost box to the hit. A child can paint over
// its parent, so stop at the selection, and never look through an image.
function background(path: readonly MeasuredElement[], item: MeasuredElement) {
  for (let i = path.indexOf(item); i >= 0; i--) {
    const fill = path[i]!.fill
    if (fill) return fill
  }
  return undefined
}

function solid(value: string | undefined): Rgb | null {
  if (!value || !/^#[0-9a-f]{6}(?:ff)?$/i.test(value)) return null
  const channel = (start: number) => parseInt(value.slice(start, start + 2), 16) / 255
  return [channel(1), channel(3), channel(5)]
}

function contrast(ink: string | undefined, ground: string | undefined) {
  const a = solid(ink)
  const b = solid(ground)
  return html`<div className="db-contrast">
    <dt>지정색 대비</dt>
    <dd>${a && b ? contrastRatio(a, b).toFixed(2) + '∶1' : '확인 불가'}</dd>
  </div>`
}

function paint(name: string, value: string | undefined) {
  if (!value) return null
  const pattern = value === 'gradient' ? '그라데이션' : value === 'picture' ? '이미지' : null
  return html`<div className="db-paint">
    <dt>${!pattern && html`<i aria-hidden="true" style=${{ backgroundColor: value }}></i>`}${name}</dt>
    <dd>${pattern ?? value.toUpperCase()}</dd>
  </div>`
}

// The pointer and its pin can be anywhere in a box. The numbers describe
// the top left of the element itself, in the original drawing.
export function shiftedPixel(start: number, delta: number) {
  return delta ? Number((start + delta).toFixed(3)) : start
}

function axis(label: string, field: Ref<HTMLDataElement>, start: number, delta = 0) {
  return html`<div>
    <dt>${label}</dt>
    <dd>
      ${delta !== 0 && html`<span className="db-was-at">${start} → </span>`}
      <data ref=${field}></data>
    </dd>
  </div>`
}

const ORIGINS = ['page', 'around'] as const

/** From where the numbers of an element count. One that lies in no other has the page alone. */
export function OriginSwitch({ origin, outer }: { origin: Signal<Origin>; outer: MeasuredElement | undefined }) {
  if (outer === undefined) return null
  return html`
    <div className="db-origin" role="group" aria-label="좌표 기준">
      ${ORIGINS.map(one => html`
        <button key=${one} type="button" aria-pressed=${origin.value === one} title=${one === 'page' ? '시안 왼쪽 위에서 잽니다' : `「${nameOf(outer)}」 왼쪽 위에서 잽니다`}
          onClick=${() => { origin.value = one }}>${one === 'page' ? '시안 기준' : '부모 기준'}</button>`)}
    </div>`
}

/** What the sides of a box keep from those of the one around it: at the top, the right, the bottom and the left. */
export function distancesIn(outer: MeasuredElement, { x, y, width, height }: MeasuredElement) {
  const [top, right, bottom, left] = [
    y - outer.y, outer.x + outer.width - x - width, outer.y + outer.height - y - height, x - outer.x,
  ].map(tidy) as [number, number, number, number]
  return { top, right, bottom, left }
}

/** A length in px as a person reads it. */
export const tidy = (px: number) => Number(px.toFixed(2))

export function Distances({ outer, item }: { outer: MeasuredElement; item: MeasuredElement }) {
  const { top, right, bottom, left } = distancesIn(outer, item)
  return html`<div><dt>「${nameOf(outer)}」 테두리까지</dt><dd className="db-distances">위 ${top} · 오른쪽 ${right} · 아래 ${bottom} · 왼쪽 ${left}</dd></div>`
}

interface Placement {
  /** A proposed offset, in drawing pixels. */
  move?: ReadonlySignal<Point | null>
  /** The absolute position on the yellow label during a direct drag. */
  preview?: ReadonlySignal<Point | null>
}

function display(field: HTMLDataElement, pixel: number) {
  const text = String(pixel)
  if (field.value === text) return
  field.value = text
  if (field.firstChild) field.firstChild.nodeValue = text
  else field.textContent = text
}

// The two values follow the label in the same pointer sample. Leave the
// rest of the inspector alone and restore the last placement on Escape.
function Dimensions({ item, outer, move, preview }: { item: MeasuredElement; outer: MeasuredElement | undefined } & Placement) {
  const by = move?.value
  const from = { x: tidy(item.x - (outer?.x ?? 0)), y: tidy(item.y - (outer?.y ?? 0)) }
  const x = useRef<HTMLDataElement>(null)
  const y = useRef<HTMLDataElement>(null)
  useLayoutEffect(() => {
    const left = x.current, top = y.current
    if (!left || !top) return
    const show = (position: Point | null) => {
      display(left, position ? tidy(position.x - (outer?.x ?? 0)) : shiftedPixel(from.x, by?.x ?? 0))
      display(top, position ? tidy(position.y - (outer?.y ?? 0)) : shiftedPixel(from.y, by?.y ?? 0))
    }
    if (!preview) return show(null)
    return preview.subscribe(show)
  }, [item, outer, preview, by])
  return html`
    <dl className="db-geometry" aria-label="요소 위치와 크기">
      ${axis('X', x, from.x, by?.x)}
      ${axis('Y', y, from.y, by?.y)}
      <div><dt>폭 × 높이</dt><dd>${item.width} × ${item.height}</dd></div>
      ${outer && html`<${Distances} outer=${outer} item=${item} />`}
    </dl>`
}

/** The boxes around an element, and the element itself. Any of them can be chosen instead. */
export function Ancestors({ inspection: { path, item, choose }, isStill, children }: {
  inspection: Extract<Inspection, { kind: 'found' }>; isStill?: boolean; children?: ReactNode
}) {
  return html`
    <div className="db-ancestors" role="group" aria-label="상위 요소와 선택한 요소">
      ${path.map((box, index) => html`
        <span key=${box.mark}>
          ${index > 0 && html`<span aria-hidden="true">›</span>`}
          <button type="button" aria-pressed=${box === item} title=${nameOf(box)} disabled=${isStill}
            onClick=${() => choose(box)}>${nameOf(box)}</button>
        </span>`)}
      ${children}
    </div>`
}

/** `word` was left here before. */
export function ElementProperties({ inspection, origin, word, move, preview, children }: {
  inspection: Inspection; origin: Signal<Origin>; word?: Word; children?: ReactNode
} & Placement) {
  if (!inspection) return null
  if (inspection.kind === 'changed') return html`<p className="db-inspect" role="status">다른 그림에 남긴 메모입니다.</p>`
  if (inspection.kind === 'reading') return html`<p className="db-inspect" role="status">요소를 찾고 있습니다.</p>`
  if (inspection.kind === 'failed') return html`<p className="db-inspect" role="status">${inspection.reason} 메모는 남길 수 있습니다.</p>`
  if (inspection.kind === 'empty') return html`<p className="db-inspect">이 위치에는 측정한 요소가 없습니다.</p>`
  const { item, path } = inspection
  const { font } = item
  const ground = font ? background(path, item) : item.fill
  const about = word && aboutIn(path, word)
  const outer = outerOf(inspection.measured.elements, item)
  const from = origin.value === 'around' ? outer : undefined
  return html`
    <section className="db-inspect" aria-label="요소 속성">
      <div className="db-inspect-head">
        <h2>요소 속성</h2>
        <${OriginSwitch} origin=${origin} outer=${outer} />
        <span>${from ? `「${nameOf(from)}」` : '시안'} 왼쪽 위 (0, 0) · X 오른쪽 · Y 아래 · px</span>
        <${Dimensions} item=${item} outer=${from} move=${move} preview=${preview} />
      </div>
      <${Ancestors} inspection=${inspection} isStill=${!!move}>
        ${!move && html`<${SourceButton} key=${JSON.stringify([inspection.fields, item.mark])}
          line=${inspection.line} fields=${inspection.fields} mark=${item.mark} name=${nameOf(item)} />`}
        ${children}
      <//>
      ${!move && (font || ground || item.part) && html`<dl className="db-properties" aria-live="polite">
        ${font && html`
          <div><dt>지정 글꼴${font.style && ' · ' + (font.style === 'italic' ? '기울임' : font.style)}</dt><dd>${font.family}</dd></div>
          <div><dt>글자 크기</dt><dd>${font.size}px</dd></div>
          <div><dt>굵기</dt><dd>${font.weight}</dd></div>
          ${paint('글자색', font.ink)}
          ${paint('배경색', ground)}
          ${contrast(font.ink, ground)}`}
        ${!font && paint('배경색', ground)}
        ${item.part && html`<div><dt>컴포넌트</dt><dd>${item.part}</dd></div>`}
      </dl>`}
      ${about && item !== about && html`<p>메모 위치 · ${nameOf(about)}</p>`}
    </section>`
}
