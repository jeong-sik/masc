/** What the person looks with: the drafts as small pictures, the frames, and one draft alone or several beside each other. */

import { useEffect, useRef, type PointerEvent } from 'react'
import './design-look.css'
import { html } from '../../lib/html'
import type { Frame } from './design-frames'
import { received } from './design-leaf'
import { ZOOM_LEVELS, type ZoomMode } from './design-lie'
import type { Shelf } from './design-pictures'
import { ReferencePicture } from './design-reference'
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
      clearTimeout(timer.current)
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

function Thumb({ shelf, sheet, index, stand, held }: {
  shelf: Shelf; sheet: Sheet; index: number; stand: Stand; held: boolean
}) {
  const { name, number } = sheet
  const picture = sheet.draft === null || sheet.shot === undefined ? undefined : received(shelf.picture(sheet.shot.picture))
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
        ${sheet.draft === null && html`<${ReferencePicture} image=${sheet.shot} thumbnail />`}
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
        <${Thumb} key=${sheet.draft ?? 'reference'} shelf=${shelf} sheet=${sheet} index=${index} stand=${stand} held=${chosen === index} />`)}
    </div>`
}

/** Widths as people call them. A sheet of paper keeps its size. */
const TELEPHONE = 600
const TABLET = 1000

/** Short visible label that tells 390, 768, 1440, 1440 dark, and 1920x1080 apart at a glance. */
export function frameLabel(name: string): string {
  const trimmed = name.trim()
  const dark = /\s+dark$/i.test(trimmed)
  const base = dark ? trimmed.replace(/\s+dark$/i, '') : trimmed
  const sized = base.replace(/^(\d+)x(\d+)$/i, '$1×$2')
  return dark ? `${sized} 다크` : sized
}

export function frameName({ name, width }: Frame): string {
  const label = frameLabel(name)
  const base = name.trim().replace(/\s+dark$/i, '')
  if (!/^\d+$/.test(base)) return label
  const device = width < TELEPHONE ? '휴대폰' : width < TABLET ? '태블릿' : '넓은 화면'
  return `${device} ${label}`
}

const outline = (frame: Frame) => (frame.width < TABLET ? 'M7 3h10v18H7z' : 'M3 5h18v12H3zM8 21h8')

export function DesignFrames({ frames, frame, onFrame }: {
  frames: readonly Frame[]; frame: string; onFrame: (name: string) => void
}) {
  if (frames.length < 2) return null
  return html`
    <div className="db-pair db-frames" role="group" aria-label="화면 폭">
      ${frames.map(one => {
        const label = frameLabel(one.name)
        const title = frameName(one)
        return html`
          <button
            key=${one.name} type="button" className="db-sign db-sign-labeled" aria-pressed=${one.name === frame}
            aria-label=${title} title=${title} onClick=${() => onFrame(one.name)}
          >
            <svg viewBox="0 0 24 24" aria-hidden="true"><path d=${outline(one)} /></svg>
            <span aria-hidden="true">${label}</span>
          </button>`
      })}
    </div>`
}

export function DesignAlone({ stand }: { stand: Stand }) {
  if (!stand.roomy && !stand.canOverlay) return null
  return html`
    <div className="db-pair" role="group" aria-label="놓는 법">
      ${stand.roomy && html`
        <button
          type="button" className="db-sign" aria-pressed=${stand.view === 'beside'}
          aria-label="나란히" title="나란히 (V)" onClick=${() => stand.setView('beside')}
        >
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 5h6v14H3zM15 5h6v14h-6z" /></svg>
        </button>`}
      <button
        type="button" className="db-sign" aria-pressed=${stand.view === 'alone'}
        aria-label="한 장씩" title="한 장씩 (V)" onClick=${() => stand.setView('alone')}
      >
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 5h16v14H4z" /></svg>
      </button>
      ${stand.canOverlay && html`
        <button
          type="button" className="db-sign" aria-pressed=${stand.view === 'overlay'}
          aria-label="겹쳐 비교" title="겹쳐 비교 (V)" onClick=${() => stand.setView('overlay')}
        >
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 5h16v14H4zM12 3v18" /></svg>
        </button>`}
    </div>`
}

export function zoomLabel(zoom: ZoomMode): string {
  switch (zoom) {
    case 'whole': return '전체'
    case 'fit': return '맞춤'
    default: return `${Math.round(zoom * 100)}%`
  }
}

function zoomTitle(level: ZoomMode): string {
  switch (level) {
    case 'whole': return '시안을 모두 한눈에 (Shift 1)'
    case 'fit': return '화면 맞춤 (0)'
    default: return `${zoomLabel(level)} 확대`
  }
}

export function DesignZoom({ stand }: { stand: Stand }) {
  return html`
    <div className="db-pair db-zoom" role="group" aria-label="확대 비율">
      <span className="db-zoom-now">${zoomLabel(stand.scale)}</span>
      ${ZOOM_LEVELS.map(level => {
        const label = zoomLabel(level)
        return html`
          <button
            key=${String(level)} type="button" className="db-sign db-sign-text" aria-pressed=${stand.zoom === level}
            aria-label=${`확대 ${label}`} title=${zoomTitle(level)}
            onClick=${() => stand.setZoom(level)}
          >${label}</button>`
      })}
    </div>`
}

/** A pin as it lies on the page: round, with one sharp corner. */
export const BUBBLE = 'M4 20v-8a8 8 0 1 1 8 8z'

export function DesignPinToggle({ stand }: { stand: Stand }) {
  const hidden = stand.pinsHidden
  const label = hidden ? '핀 보이기' : '핀 숨기기'
  return html`
    <button
      type="button" className="db-sign db-sign-labeled db-pin-toggle" aria-pressed=${hidden}
      aria-label=${label} title=${`${label} (H)`} onClick=${stand.togglePins}
    >
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d=${hidden ? `${BUBBLE}M4 4l16 16` : BUBBLE} /></svg>
      <span aria-hidden="true">${label}</span>
    </button>`
}

export function DesignHelpToggle({ stand }: { stand: Stand }) {
  return html`
    <button
      type="button" className="db-sign db-sign-text db-help-toggle" aria-expanded=${stand.helpOpen}
      title="쓰는 법과 단축키 (?)" onClick=${stand.toggleHelp}
    >쓰는 법</button>`
}
