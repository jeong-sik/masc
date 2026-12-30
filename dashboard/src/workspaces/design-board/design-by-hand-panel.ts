/** The panel in which a person gives an element of a draft another place, size and look, and the row that makes a new draft
 *  of all that they changed. */

import { useEffect, useEffectEvent, useState, type ChangeEvent, type FocusEvent, type KeyboardEvent, type ReactNode } from 'react'
import { html } from '../../lib/html'
import { isAtMostShifted, isEditableTarget, isImeComposing } from '../../lib/keyboard'
import type { MeasuredElement } from './design-answers'
import type { Bench, Grasp, Hands } from './design-by-hand'
import { countOf, MOST_PX, rowOf, sayChanges, sayScreens, STILL, type Extent, type Pads } from './design-by-hand-changes'
import type { Elements, Measurements } from './design-elements'
import { Ancestors, Distances, nameOf, OriginSwitch, tidy, type Inspection } from './design-inspect'
import type { Pinning } from './design-pinning'
import { guardSecondTap, type Tap } from './design-touch'
import './design-by-hand.css'

const TOOLS = [['change', '직접 고치기'], ['say', '말 남기기']] as const

/** What a press on a draft is for. */
export function ToolSwitch({ pinning: { tool, take } }: { pinning: Pinning }) {
  return tool !== null && html`
    <div className="db-tools" role="group" aria-label="요소로 할 일">
      ${TOOLS.map(([one, name]) => html`
        <button key=${one} type="button" aria-pressed=${tool === one} onClick=${() => take(one)}>${name}</button>`)}
    </div>`
}

function numberIn(text: string): number | null {
  const said = text.trim().replace(',', '.')
  return said !== '' && Number.isFinite(Number(said)) ? Number(said) : null
}

/** A number to type over, and a length if nothing else is said. The arrow keys take it one step on, and with Shift ten. */
function NumberField({ label, name = label, value, orElse = '0', least = 0, most = MOST_PX, step = 1, onGive }: {
  label: string
  /** What it is of, where the label alone does not say so. */
  name?: string
  value: number | undefined
  /** Stands there while there is no value. */
  orElse?: string
  least?: number; most?: number; step?: number
  onGive: (to: number) => void
}) {
  const [own, setOwn] = useState<string | null>(null)
  const offer = (to: number | null) => {
    setOwn(null)
    if (to === null) return
    const next = tidy(Math.max(least, Math.min(most, to)))
    if (value === undefined || next !== tidy(value)) onGive(next)
  }
  const key = (event: KeyboardEvent<HTMLInputElement>) => {
    // What is typed here and not yet given is taken back by the browser, and not by the board.
    if (own !== null && (event.metaKey || event.ctrlKey)) event.stopPropagation()
    if (!isAtMostShifted(event)) return
    const way = event.key === 'ArrowUp' ? 1 : event.key === 'ArrowDown' ? -1 : 0
    if (way !== 0) offer(((own === null ? null : numberIn(own)) ?? value ?? 0) + way * step * (event.shiftKey ? 10 : 1))
    else if (own === null) return
    else if (event.key === 'Enter') offer(numberIn(own))
    // The value comes back, and the panel stays.
    else if (event.key === 'Escape') setOwn(null)
    else return
    event.preventDefault()
  }
  return html`
    <label className="db-field">
      <span>${label}</span>
      <input type="text" inputMode=${least < 0 ? 'text' : 'decimal'} autoComplete="off" aria-label=${name} placeholder=${orElse}
        value=${own ?? (value === undefined ? '' : String(tidy(value)))}
        onFocus=${({ currentTarget }: FocusEvent<HTMLInputElement>) => currentTarget.select()}
        onChange=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => setOwn(currentTarget.value)}
        onBlur=${() => { if (own !== null) offer(numberIn(own)) }}
        onKeyDown=${key} />
    </label>`
}

const TAKES = { fixed: '고정', hug: '내용만큼', fill: '꽉 채움', share: '비율' } as const
type Takes = keyof typeof TAKES
const isTakes = (text: string): text is Takes => Object.hasOwn(TAKES, text)

/** How wide or high an element is, and how it comes to that. */
function ExtentField({ label, px, takes, canFill, onGive }: {
  label: string; px: number; takes: Takes; canFill: boolean; onGive: (to: Extent) => void
}) {
  const choose = ({ currentTarget: { value } }: ChangeEvent<HTMLSelectElement>) => {
    if (!isTakes(value) || value === 'share') return
    onGive(value === 'fixed' ? tidy(px) : value)
  }
  // A share of something else is what the page says. Nobody gives it here.
  const choices = (['fixed', 'hug', 'fill', 'share'] as const).filter(one => one === takes || (one !== 'share' && (one !== 'fill' || canFill)))
  return html`
    <span className="db-field-pair">
      <${NumberField} label=${label} value=${px} onGive=${onGive} />
      <select aria-label=${`${label} 정하는 법`} value=${takes} onChange=${choose}>
        ${choices.map(one => html`<option key=${one} value=${one}>${TAKES[one]}</option>`)}
      </select>
    </span>`
}

const hexOf = (value: string | undefined) => /^#[0-9a-f]{6}/i.exec(value ?? '')?.[0]
/** Not one colour, and so nothing that a field for one could show. */
const MANY = { gradient: '그라데이션', picture: '이미지' } as const
const isMany = (value: string | undefined): value is keyof typeof MANY => value === 'gradient' || value === 'picture'

/** `value` is a name of the foundation, or a colour by itself. */
function ColourField({ label, value, colours, onGive }: {
  label: string; value: string | undefined; colours: Measurements['colours']; onGive: (to: string) => void
}) {
  const named = colours.find(({ name }) => name === value)
  const plain = isMany(value) ? MANY[value] : value === undefined ? '없음' : '직접 고른 색'
  return html`
    <span className="db-field-pair">
      <label className="db-field"><span>${label}</span>
        <input type="color" aria-label=${label} value=${hexOf(named?.is ?? value) ?? '#ffffff'}
          onChange=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => onGive(currentTarget.value)} />
      </label>
      ${colours.length > 0 && html`
        <select aria-label=${`${label} 이름`} value=${named?.name ?? ''}
          onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => { if (currentTarget.value !== '') onGive(currentTarget.value) }}>
          ${named === undefined && html`<option value="">${plain}</option>`}
          ${colours.map(({ name }) => html`<option key=${name} value=${name}>${name}</option>`)}
        </select>`}
    </span>`
}

const Group = ({ name, children }: { name: string; children?: ReactNode }) => html`
  <div className="db-field-group" role="group" aria-label=${name}><strong aria-hidden="true">${name}</strong>${children}</div>`

const SIDES = ['위', '오른쪽', '아래', '왼쪽'] as const
const NO_PADS: Pads = [0, 0, 0, 0]
const withPad = ([top, right, bottom, left]: Pads, side: number, to: number): Pads =>
  [side === 0 ? to : top, side === 1 ? to : right, side === 2 ? to : bottom, side === 3 ? to : left]
const ALIGNS = [['start', '왼쪽'], ['center', '가운데'], ['end', '오른쪽']] as const

function Letters({ grasp: { measured, given, give }, sizes, colours }: { grasp: Grasp } & Pick<Measurements, 'sizes' | 'colours'>) {
  const { font, room } = measured
  if (font === undefined) return null
  const size = given.size ?? font.named?.size ?? font.size
  const named = sizes.find(({ name }) => name === size)
  const align = given.align ?? font.align ?? 'start'
  return html`
    <${Group} name="글자">
      <span className="db-field-pair">
        <${NumberField} label="크기" name="글자 크기" value=${typeof size === 'number' ? size : named?.px ?? font.size} least=${1} onGive=${(to: number) => give({ size: to })} />
        ${sizes.length > 0 && html`
          <select aria-label="글자 크기 이름" value=${named?.name ?? ''}
            onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => { if (currentTarget.value !== '') give({ size: currentTarget.value }) }}>
            ${named === undefined && html`<option value="">직접 적은 크기</option>`}
            ${sizes.map(({ name, px }) => html`<option key=${name} value=${name}>${name} · ${px}px</option>`)}
          </select>`}
      </span>
      <${NumberField} label="굵기" value=${given.weight ?? font.weight} least=${1} most=${1000} step=${100} onGive=${(to: number) => give({ weight: to })} />
      <${NumberField} label="줄 높이" value=${given.lead ?? font.lead} orElse="자동" most=${10} step=${0.05} onGive=${(to: number) => give({ lead: to })} />
      <${NumberField} label="자간 em" value=${given.tracking ?? font.tracking ?? 0} least=${-1} most=${10} step=${0.01} onGive=${(to: number) => give({ tracking: to })} />
      <${ColourField} label="글자색" value=${given.ink ?? font.named?.ink ?? font.ink} colours=${colours} onGive=${(to: string) => give({ ink: to })} />
      ${room?.width !== undefined && html`
        <span className="db-tools" role="group" aria-label="글자 맞춤">
          ${ALIGNS.map(([to, name]) => html`
            <button key=${to} type="button" aria-pressed=${align === to} onClick=${() => give({ align: to })}>${name}</button>`)}
        </span>`}
    <//>`
}

/** All that an element can be given. */
function Fields({ grasp, measured: { elements, colours, sizes }, hands }: { grasp: Grasp; measured: Measurements; hands: Hands }) {
  const { measured, box, outer, given, give, nudge, screens } = grasp
  const { room, part, ground, fill } = measured
  const from = hands.origin.value === 'around' ? outer : undefined
  const at = { x: box.x - (from?.x ?? 0), y: box.y - (from?.y ?? 0) }
  const { moved = STILL } = given
  /** So far it can be moved from its place. */
  const within = (side: 'x' | 'y') => ({ least: at[side] - moved[side] - MOST_PX, most: at[side] - moved[side] + MOST_PX })
  const pads = given.pads ?? room?.pads ?? NO_PADS
  const takes = (side: 'width' | 'height') => {
    const asked = given[side]
    return asked === undefined ? room?.[side] : typeof asked === 'number' ? 'fixed' : asked
  }
  const width = takes('width'), height = takes('height')
  const every = hands.every.value && part !== undefined, narrow = hands.narrow.value && screens !== undefined
  return html`
    <div className="db-fields">
      <${Group} name="위치">
        <${NumberField} label="X" value=${at.x} ...${within('x')} onGive=${(to: number) => nudge({ x: to - at.x, y: 0 })} />
        <${NumberField} label="Y" value=${at.y} ...${within('y')} onGive=${(to: number) => nudge({ x: 0, y: to - at.y })} />
        <${OriginSwitch} origin=${hands.origin} outer=${outer} />
        ${from && html`<dl className="db-geometry"><${Distances} outer=${from} item=${box} /></dl>`}
        ${rowOf(elements, measured).length > 1 && html`
          <span className="db-tools" role="group" aria-label="순서">
            <button type="button" disabled=${grasp.beside(-1) === null} onClick=${() => grasp.step(-1)}>앞으로</button>
            <button type="button" disabled=${grasp.beside(1) === null} onClick=${() => grasp.step(1)}>뒤로</button>
          </span>`}
      <//>
      ${room === undefined && html`<p role="status">요소의 속성을 재고 있습니다.</p>`}
      ${width !== undefined && height !== undefined && html`
        <${Group} name="크기">
          <${ExtentField} label="폭" px=${box.width} takes=${width} canFill=${true} onGive=${(to: Extent) => give({ width: to })} />
          <${ExtentField} label="높이" px=${box.height} takes=${height} canFill=${room?.among !== undefined || room?.free === true}
            onGive=${(to: Extent) => give({ height: to })} />
        <//>
        <${Group} name="안쪽 여백">
          ${SIDES.map((side, index) => html`
            <${NumberField} key=${side} label=${side} name=${`안쪽 여백 ${side}`} value=${pads[index]}
              onGive=${(to: number) => give({ pads: withPad(pads, index, to) })} />`)}
        <//>`}
      ${room !== undefined && html`
        <${Group} name="모양">
          ${room.sets && html`<${NumberField} label="사이 간격" value=${given.gap ?? room.sets.gap} onGive=${(to: number) => give({ gap: to })} />`}
          <${NumberField} label="모서리" value=${given.radius ?? room.radius} onGive=${(to: number) => give({ radius: to })} />
          <${NumberField} label="불투명도 %" value=${(given.opacity ?? room.opacity ?? 1) * 100} most=${100}
            onGive=${(to: number) => give({ opacity: to / 100 })} />
          <${ColourField} label="배경색" value=${given.ground ?? ground ?? fill} colours=${colours} onGive=${(to: string) => give({ ground: to })} />
        <//>
        <${Letters} grasp=${grasp} sizes=${sizes} colours=${colours} />`}
      ${(screens !== undefined || part !== undefined) && html`
        <${Group} name="바꿀 곳">
          ${screens !== undefined && html`
            <label className="db-check"><input type="checkbox" checked=${narrow} onChange=${() => grasp.reachTo(every, !narrow)} />
              이 폭에서만 (${sayScreens(screens)})</label>`}
          ${part !== undefined && html`
            <label className="db-check"><input type="checkbox" checked=${every} onChange=${() => grasp.reachTo(!every, narrow)} />
              「${part}」의 모든 자리</label>`}
        <//>`}
    </div>`
}

function whyNone(inspection: Inspection): string {
  switch (inspection?.kind) {
    case 'failed': return inspection.reason
    case 'empty': return '이 위치에는 측정한 요소가 없습니다.'
    default: return '요소를 찾고 있습니다.'
  }
}

/** `children` closes it. */
export function ChangeElement({ pinning, inspection, grasp, tap, children }: {
  pinning: Pinning; inspection: Inspection; grasp: Grasp | null; tap?: Tap; children?: ReactNode
}) {
  return html`
    <div className="db-hand db-by-hand" role="group" aria-label="요소 고치기" onClickCapture=${guardSecondTap(tap)}>
      <div className="db-by-hand-top"><${ToolSwitch} pinning=${pinning} />${children}</div>
      ${grasp === null || inspection?.kind !== 'found' ? html`<p role="status">${whyNone(inspection)}</p>` : html`
        <${Ancestors} inspection=${inspection} />
        <${Fields} key=${grasp.measured.mark} grasp=${grasp} measured=${inspection.measured} hands=${pinning.board.hands} />`}
    </div>`
}

/** A note of a draft has room for so many characters (`longest_note` in lib/design_studio_worker/design_studio_exports.ml). */
const LONGEST_NOTE = 500

function noteOf({ hand, own: { frame, picture } }: Bench, elements: Elements, design: string, draft: number): string {
  const measured = elements.of({ design, draft, frame, picture }).peek()
  const names = new Map<string, MeasuredElement>(measured.kind === 'here' ? measured.elements.map(item => [item.mark, item]) : [])
  const letters = Array.from(sayChanges(hand.changes.peek(), (mark) => {
    const item = names.get(mark)
    return item === undefined ? mark : nameOf(item)
  }))
  return letters.length > LONGEST_NOTE ? `${letters.slice(0, LONGEST_NOTE - 1).join('')}…` : letters.join('')
}

const TURNS = [
  { way: 'undo', can: 'canUndo', name: '되돌리기', keys: '⌘Z', path: 'M8 5 4 9l4 4M4 9h10a6 6 0 0 1 0 12h-3' },
  { way: 'redo', can: 'canRedo', name: '다시 하기', keys: '⌘⇧Z', path: 'm16 5 4 4-4 4M20 9H10a6 6 0 0 0 0 12h3' },
] as const

type Kept = (made: number, from: number) => void | Promise<void>

/** All that was changed in one draft, for as long as there is something of it to keep or to take back. */
function ByHandBar({ pinning, draft, onKept }: { pinning: Pinning; draft: number; onKept: Kept }) {
  const bench = pinning.bench(draft)
  if (bench === undefined) return null
  const { hand } = bench
  const count = countOf(hand.changes.value), standing = hand.standing.value
  if (count === 0 && !hand.canUndo.value && !hand.canRedo.value && standing.kind !== 'failed') return null
  const isKeeping = standing.kind === 'keeping'
  const keep = async () => {
    const made = await hand.keep(noteOf(bench, pinning.board.elements, pinning.design, draft))
    if (made !== null) await onKept(made, draft)
  }
  return html`
    <div className="db-changes" role="group" aria-label=${`시안 ${draft}에서 고친 것`}>
      <p><strong>시안 ${draft}</strong> ${count === 0 ? '고친 것이 없습니다.' : `고친 것 ${count}개`}</p>
      <p role="status" className="db-note">${standing.kind === 'failed' ? standing.say : standing.kind === 'drawing' ? '그리는 중' : ''}</p>
      ${standing.kind === 'failed' && html`<button type="button" className="db-key db-soft" onClick=${hand.retry}>다시 그리기</button>`}
      ${pinning.pointed === null && count > 0 && html`<${ToolSwitch} pinning=${pinning} />`}
      <span className="db-pair">
        ${TURNS.map(({ way, can, name, keys, path }) => html`
          <button key=${way} type="button" className="db-sign" aria-label=${name} title=${`${name} (${keys})`}
            disabled=${isKeeping || !hand[can].value} onClick=${hand[way]}>
            <svg viewBox="0 0 24 24" aria-hidden="true"><path d=${path} /></svg>
          </button>`)}
      </span>
      <button type="button" className="db-key db-soft" disabled=${count === 0 || isKeeping} onClick=${hand.clear}>모두 취소</button>
      <button type="button" className="db-key" aria-busy=${isKeeping} disabled=${count === 0 || isKeeping} onClick=${keep}>
        ${isKeeping ? '만드는 중' : '새 시안으로 만들기'}</button>
    </div>`
}

/** A row for each draft on display that was changed. The usual keys take back the last step, or do it again. */
export function ByHandBars({ pinning, drafts, onKept }: { pinning: Pinning; drafts: readonly number[]; onKept: Kept }) {
  const { pointed, bench } = pinning
  const turn = useEffectEvent((way: 'undo' | 'redo') => {
    // First where the person is at work, and then in the draft that this page is about, which is the last one.
    const order = [...(pointed?.kind === 'place' ? [pointed.place.draft] : []), ...[...drafts].reverse()]
    const can = way === 'undo' ? 'canUndo' : 'canRedo'
    const hand = order.flatMap(draft => bench(draft)?.hand ?? []).find(one => one[can].peek())
    hand?.[way]()
    return hand !== undefined
  })
  useEffect(() => {
    const key = (event: globalThis.KeyboardEvent) => {
      const { target } = event
      if (event.code !== 'KeyZ' || !(event.metaKey || event.ctrlKey) || event.altKey || event.defaultPrevented || isImeComposing(event)) return
      // Words that somebody writes have their own way back.
      if (isEditableTarget(target) && !(target instanceof Element && target.closest('.db-by-hand'))) return
      if (turn(event.shiftKey ? 'redo' : 'undo')) event.preventDefault()
    }
    window.addEventListener('keydown', key)
    return () => window.removeEventListener('keydown', key)
  }, [])
  return html`${drafts.map(draft => html`<${ByHandBar} key=${draft} pinning=${pinning} draft=${draft} onKept=${onKept} />`)}`
}
