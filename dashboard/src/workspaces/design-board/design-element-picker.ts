/** Inspect a measured box without trying to hit a small or overlapping target. */
import { useEffect, useMemo, useRef, useState, type ChangeEvent, type KeyboardEvent } from 'react'
import { html } from '../../lib/html'
import { isAtMostShifted, isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import type { Shot } from './design-answers'
import { nameOf } from './design-inspect'
import type { Pinning } from './design-pinning'

interface Choice {
  readonly draft: number
  readonly name: string
  readonly shot: Shot
}

// Put the pin at a whole pixel shared by the element and the drawing.
// Clipped boxes can have their centre outside the drawing.
function middle(start: number, size: number, extent: number) {
  if (start + size <= 0 || start >= extent) return undefined
  const first = Math.ceil(Math.max(0, start))
  const last = Math.floor(Math.min(extent - 1, start + size))
  return size > 0 && first <= last ? Math.round((first + last) / 2) : undefined
}

function PickOnSheet({ pinning, sheet }: { pinning: Pinning; sheet: Choice }) {
  const { design, board: { elements } } = pinning
  const { draft, name, shot: { picture, frame, width, height } } = sheet
  const fields = useMemo(() => ({ design, draft, frame, picture }), [design, draft, frame, picture])
  const measured = elements.of(fields).value
  useEffect(() => elements.read(fields), [elements, fields])
  const choices = useMemo(() => measured.kind === 'here' ? measured.elements.flatMap(item => {
    const x = middle(item.x, item.width, width)
    const y = middle(item.y, item.height, height)
    return x === undefined || y === undefined ? [] : [{ item, x, y }]
  }) : [], [measured, width, height])
  // A closed native select can fire change at every arrow press. Keep it
  // mounted until the reader confirms, so every entry remains reachable.
  const browsing = useRef(false)
  const [candidate, setCandidate] = useState('')
  const choose = (picked: string) => {
    const place = choices.find(({ item }) => item.mark === picked)
    if (place) pinning.put({ draft, picture, frame, picked, x: place.x, y: place.y })
  }
  const key = (event: KeyboardEvent<HTMLSelectElement>) => {
    preventRepeatedEnter(event)
    if (!isAtMostShifted(event)) return
    if (event.key === 'Enter' && !event.shiftKey && candidate) {
      event.preventDefault()
      choose(candidate)
    } else if (event.key.startsWith('Arrow') || ['Home', 'End', 'PageUp', 'PageDown'].includes(event.key)
      || (event.key.length === 1 && event.key !== ' ')) {
      browsing.current = true
    }
  }
  const change = (event: ChangeEvent<HTMLSelectElement>) => {
    if (browsing.current) setCandidate(event.currentTarget.value)
    else choose(event.currentTarget.value)
  }
  return html`
    <div className="db-pick-sheet" tabIndex=${-1}>
      <strong>${name} · ${width} × ${height} px</strong>
      ${measured.kind === 'failed' ? html`
        <p role="status">${measured.say}</p>
        <button type="button" className="db-key db-soft" onClick=${(event: { currentTarget: HTMLButtonElement }) => {
          event.currentTarget.parentElement?.focus({ preventScroll: true })
          elements.read(fields)
        }}>다시 읽기</button>`
        : measured.kind !== 'here' ? html`<p role="status">요소를 찾고 있습니다.</p>`
        : !choices.length ? html`<p role="status">시안 안에서 선택할 수 있는 요소가 없습니다.</p>`
        : html`
          <div className="db-pick-action">
            <select aria-label=${name + ' 요소 선택'} value=${candidate} onChange=${change}
              onKeyDown=${key} onPointerDown=${() => { browsing.current = false }}>
              <option value="" disabled>요소 선택</option>
              ${choices.map(({ item }) => html`
                <option key=${item.mark} value=${item.mark}>${nameOf(item)} · X ${item.x}　Y ${item.y}</option>`)}
            </select>
            ${candidate && html`<button type="button" className="db-key" aria-keyshortcuts="Enter" aria-label=${name + ' 속성 보기'}
              onClick=${() => choose(candidate)}>속성 보기 <kbd>Enter</kbd></button>`}
          </div>`}
    </div>`
}

export function ElementPicker({ pinning, choices, onClose }: {
  pinning: Pinning; choices: readonly Choice[]; onClose: () => void
}) {
  const panel = useRef<HTMLDivElement>(null)
  useEffect(() => { panel.current?.focus({ preventScroll: true }) }, [])
  const dismiss = (event: KeyboardEvent) => {
    if (!isDismissEscape(event)) return
    event.preventDefault()
    event.stopPropagation()
    panel.current?.closest('footer')?.querySelector<HTMLButtonElement>('.db-pick-element')?.focus()
    onClose()
  }
  return html`
    <div className="db-hand db-picker" role="region" aria-label="요소 선택" ref=${panel} tabIndex=${-1} onKeyDown=${dismiss}>
      <div>
        <strong>시안에서 요소를 누르거나 목록에서 고르세요.</strong>
        <p className="db-quiet">마우스로 끌면 이동을 제안할 수 있어요. 터치할 때는 ‘배치·부품 제안’을 눌러 손잡이를 끄세요.</p>
      </div>
      ${choices.length === 0 && html`<p role="status">요소를 보려면 시안으로 전환하세요.</p>`}
      ${choices.map(sheet => html`<${PickOnSheet} key=${JSON.stringify([pinning.design, sheet.draft, sheet.shot.frame, sheet.shot.picture])}
        sheet=${sheet} pinning=${pinning} />`)}
    </div>`
}
