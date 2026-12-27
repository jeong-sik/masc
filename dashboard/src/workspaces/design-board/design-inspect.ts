/** The pin always points to the same spot. Looking at a parent changes only
 *  the highlighted box and its measurements. */
import { signal } from '@preact/signals-react'
import { useEffect, useMemo } from 'react'
import { html } from '../../lib/html'
import type { MeasuredElement, Shot, Word } from './design-answers'
import type { Line } from './design-line'
import './design-inspect.css'

type Properties =
  | { readonly kind: 'reading' }
  | { readonly kind: 'failed'; readonly reason: string }
  | { readonly kind: 'empty' }
  | {
      readonly kind: 'found'
      readonly path: readonly MeasuredElement[]
      readonly item: MeasuredElement
      choose(item: MeasuredElement): void
    }

export type Inspection = Properties | { readonly kind: 'changed' } | null

export function useInspection(
  line: Line, design: string, position: Omit<Word, 'say'> | undefined, shown: string | undefined,
): Inspection {
  const { draft, frame, x, y, picture } = position ?? {}
  const changed = picture !== undefined && picture !== shown
  // A late result can only write the signal for its own picture and point.
  // The same drawing may have been made again since the vote opened.
  const selection = useMemo(() => {
    if (changed || !picture || draft === undefined || frame === undefined || x === undefined || y === undefined) return null
    const fields = { design, draft, frame, picture, x, y }
    const view = signal<Properties>({ kind: 'reading' })
    return { fields, view }
  }, [design, draft, frame, picture, x, y, changed])

  useEffect(() => {
    if (!selection) return
    const { fields, view } = selection
    let active = true
    void line.inspect(fields, () => active).then(reply => {
      if (!active || reply === null) return
      if (!reply.ok) {
        view.value = { kind: 'failed', reason: reply.error }
        return
      }
      const { path } = reply.value
      const choose = (item: MeasuredElement) => { view.value = { kind: 'found', path, item, choose } }
      const hit = path.at(-1)
      if (hit) choose(hit)
      else view.value = { kind: 'empty' }
    })
    return () => { active = false }
  }, [line, selection])
  return changed ? { kind: 'changed' } : selection?.view.value ?? null
}

export function SelectionBox({ item, shot }: { item: MeasuredElement; shot: Shot }) {
  const { x, y, width, height } = item
  return html`<span className="db-selection-box" aria-hidden="true" style=${{
    left: `${x / shot.width * 100}%`, top: `${y / shot.height * 100}%`,
    width: `${width / shot.width * 100}%`, height: `${height / shot.height * 100}%`,
  }}></span>`
}

function nameOf(item: MeasuredElement) {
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

function paint(name: string, value: string | undefined) {
  if (!value) return null
  const pattern = value === 'gradient' ? '그라데이션' : value === 'picture' ? '이미지' : null
  return html`<span>${name} ${pattern ?? html`
    <i aria-hidden="true" style=${{ backgroundColor: value }}></i>${value.toUpperCase()}`}</span>`
}

export function ElementProperties({ inspection }: { inspection: Inspection }) {
  if (!inspection) return null
  if (inspection.kind === 'changed') return html`<p className="db-inspect" role="status">다른 그림에 남긴 메모입니다.</p>`
  if (inspection.kind === 'reading') return html`<p className="db-inspect" role="status">요소를 찾고 있습니다.</p>`
  if (inspection.kind === 'failed') return html`<p className="db-inspect" role="status">${inspection.reason} 메모는 남길 수 있습니다.</p>`
  if (inspection.kind === 'empty') return html`<p className="db-inspect">이 위치에는 측정한 요소가 없습니다.</p>`
  const { item, path, choose } = inspection
  const { font } = item
  const leaf = path.at(-1)
  return html`
    <section className="db-inspect" aria-label="요소 속성">
      <div className="db-ancestors" role="group" aria-label="상위 요소와 선택한 요소">
        ${path.map((box, index) => html`
          <span key=${box.mark}>
            ${index > 0 && html`<span aria-hidden="true">›</span>`}
            <button type="button" aria-pressed=${box === item} title=${nameOf(box)}
              onClick=${() => choose(box)}>${nameOf(box)}</button>
          </span>`)}
      </div>
      <div className="db-properties" aria-live="polite">
        <span>${item.width} × ${item.height} px</span>
        ${item.part && html`<span>컴포넌트 · ${item.part}</span>`}
        ${font && html`
          <strong>${font.family}</strong>
          <span>${font.size}px</span>
          <span>굵기 ${font.weight}</span>
          ${font.style && html`<span>${font.style === 'italic' ? '기울임' : font.style}</span>`}
          ${paint('글자', font.ink)}`}
        ${paint('배경', item.fill)}
      </div>
      ${leaf && item !== leaf && html`<p>메모 위치 · ${nameOf(leaf)}</p>`}
    </section>`
}
