/** What the person looks with: the drafts as small pictures, the frames, and one draft alone or several beside each other. */

import { useEffect, useRef, type PointerEvent } from 'react'
import './design-look.css'
import { html } from '../../lib/html'
import type { Frame } from './design-frames'
import type { Shelf } from './design-pictures'
import type { Sheet } from './design-stage'
import type { Stand } from './design-stand'

/** A tap brings a draft. A finger that stays this long only looks at it, and lets it go when it lifts. */
const STAYS_MS = 240

function useTapOrStay(tap: () => void, stay: () => void, letGo: () => void) {
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined)
  const stayed = useRef(false)
  useEffect(() => () => clearTimeout(timer.current), [])
  return {
    onPointerDown(event: PointerEvent<HTMLButtonElement>) {
      if (event.button !== 0) return
      stayed.current = false
      event.currentTarget.setPointerCapture(event.pointerId)
      timer.current = setTimeout(() => { stayed.current = true; stay() }, STAYS_MS)
    },
    onLostPointerCapture() {
      clearTimeout(timer.current)
      if (stayed.current) letGo()
    },
    // The finger that stayed ends in a click, too.
    onClick() {
      if (stayed.current) stayed.current = false
      else tap()
    },
    onContextMenu(event: Event) { event.preventDefault() },
  }
}

function Thumb({ shelf, sheet: { name, number, shot }, index, stand, held }: {
  shelf: Shelf; sheet: Sheet; index: number; stand: Stand; held: boolean
}) {
  const picture = shot === undefined ? undefined : shelf.picture(shot.picture).value
  const touch = useTapOrStay(() => stand.bring(index), () => stand.look(index), stand.letGo)
  const stands = stand.standing.includes(index)
  const thumb = useRef<HTMLButtonElement>(null)
  // On a phone a long row of them goes along with the swiping.
  useEffect(() => { if (stands) thumb.current?.scrollIntoView({ block: 'nearest', inline: 'nearest' }) }, [stands])
  return html`
    <button
      ref=${thumb} type="button" className="db-thumb" aria-label=${`${name} 보기`} aria-current=${stands}
      data-chosen=${held || undefined} ...${touch}
    >
      <span className="db-thumb-face">
        ${picture?.kind === 'here' && html`<img src=${picture.url} alt="" draggable=${false} />`}
      </span>
      <span className="db-thumb-name" aria-hidden="true">${number}</span>
    </button>`
}

/** `tied` is what is marked on all of them together. */
export function DesignThumbs({ shelf, sheets, stand, chosen, tied }: {
  shelf: Shelf; sheets: readonly Sheet[]; stand: Stand; chosen: number | null; tied?: 'alike' | 'none' | undefined
}) {
  return html`
    <div className="db-thumbs" role="group" aria-label="시안 고르기" data-tied=${tied}>
      ${sheets.map((sheet, index) => html`
        <${Thumb} key=${sheet.draft} shelf=${shelf} sheet=${sheet} index=${index} stand=${stand} held=${chosen === index} />`)}
    </div>`
}

/** Widths as people call them. A sheet of paper keeps its size. */
const TELEPHONE = 600
const TABLET = 1000
/** What the engine writes after the size of a frame that is drawn as on a device set to dark. */
const DARK = ' dark'
const isDark = ({ name }: Frame) => name.endsWith(DARK)

export function frameName(frame: Frame): string {
  const { name, width } = frame, size = isDark(frame) ? name.slice(0, -DARK.length) : name
  const called = !/^\d+$/.test(size) ? size.replace('x', '×') : width < TELEPHONE ? '휴대폰' : width < TABLET ? '태블릿' : '넓은 화면'
  return isDark(frame) ? `${called} 다크 모드` : called
}

/** A telephone or a screen, with a moon in it for the dark. */
const outline = (frame: Frame) => (frame.width < TABLET ? 'M7 3h10v18H7z' : 'M3 5h18v12H3zM8 21h8')
  + (isDark(frame) ? `M13.6 ${frame.width < TABLET ? 9.2 : 8.2}a3.4 3.4 0 1 0 0 5.6 3 3 0 0 1 0-5.6z` : '')

export function DesignFrames({ frames, frame, onFrame }: {
  frames: readonly Frame[]; frame: string; onFrame: (name: string) => void
}) {
  if (frames.length < 2) return null
  return html`
    <div className="db-pair" role="group" aria-label="화면 폭">
      ${frames.map(one => html`
        <button
          key=${one.name} type="button" className="db-sign" aria-pressed=${one.name === frame}
          aria-label=${frameName(one)} title=${frameName(one)} onClick=${() => onFrame(one.name)}
        >
          <svg viewBox="0 0 24 24" aria-hidden="true"><path fillRule="evenodd" d=${outline(one)} /></svg>
        </button>`)}
    </div>`
}

export function DesignAlone({ stand }: { stand: Stand }) {
  if (!stand.roomy) return null
  const alone = stand.seats === 1
  return html`
    <div className="db-pair" role="group" aria-label="놓는 법">
      <button type="button" className="db-sign" aria-pressed=${!alone} aria-label="나란히" title="나란히" onClick=${() => stand.alone(false)}>
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 5h6v14H3zM15 5h6v14h-6z" /></svg>
      </button>
      <button type="button" className="db-sign" aria-pressed=${alone} aria-label="한 장씩" title="한 장씩" onClick=${() => stand.alone(true)}>
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 5h16v14H4z" /></svg>
      </button>
    </div>`
}
