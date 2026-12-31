/** The drafts as they stand before the person. One box scrolls them all, so each is at the same place of its page. */

import { useEffect, useState, type ChangeEvent, type ReactNode } from 'react'
import './design-stage.css'
import { html } from '../../lib/html'
import { designGuideLink } from '../../routes/paths'
import type { Shot } from './design-answers'
import { useBench } from './design-by-hand-stage'
import { received } from './design-leaf'
import { PANEL, scaleFor, UNDER_THE_END } from './design-lie'
import { BUBBLE } from './design-look'
import { Near } from './design-near'
import { usePinch } from './design-pinch'
import type { DraftPage, Shelf } from './design-pictures'
import { placeOn } from './design-pin-handle'
import { DesignPins, EarlierWords, holding, type Pinning } from './design-pinning'
import type { Left } from './design-pins'
import { ReferencePicture, type ReferenceImage } from './design-reference'
import type { Stand } from './design-stand'
import { Outlines, useTouch } from './design-touch'

const SHORTCUTS: readonly (readonly [string, string])[] = [
  ['1–9', '시안 선택'],
  ['← / →', '앞뒤 시안 이동'],
  ['Space', '누르고 있는 동안 자리 바꾸기'],
  ['V', '보기 전환 (나란히 · 한 장씩 · 겹쳐 비교)'],
  ['H', '핀 숨기기 · 보이기'],
  ['두 손가락으로 밀기', '시안 바깥까지 어디로든 이동'],
  ['두 손가락 벌리기 · 오므리기', '가리킨 곳에서 확대 · 축소 (⌘ · Ctrl + 휠)'],
  ['+ / - / 0 / Shift 1', '확대 · 축소 · 맞춤 · 전체'],
  ['요소 선택', '시안을 누르거나 요소 속성에서 선택'],
  ['?', '쓰는 법 열기 · 닫기'],
]
const PROPOSING: typeof SHORTCUTS = [['요소 끌기', '옮길 자리 제안 (Esc 취소)']]
const CHANGING: typeof SHORTCUTS = [
  ['요소 끌기', '옮기기 (Esc 취소)'],
  ['⌥ · Alt + 끌기', '순서는 두고 자리만 옮기기'],
  ['방향키', '고치는 요소 1px 옮기기 (Shift 10px)'],
  ['⌘Z / ⌘⇧Z', '고친 것 되돌리기 · 다시 하기'],
]

/** One draft on the stage. */
export interface DraftSheet {
  readonly draft: number
  /** How it is called here, and the number that stands for that where there is little room. */
  readonly name: string
  readonly number: number
  /** Its page in the frame on display. */
  readonly shot: Shot | undefined
  /** The page itself, when it is the one that this picture was taken of. */
  readonly page: DraftPage | undefined
  /** What was said of the draft that it was made from, and the page of that one in the same frame. */
  readonly before: { readonly words: readonly Left[]; readonly shot: Shot } | undefined
}

/** Only studio drawings have a number, an earlier drawing and a place to leave words. */
export type Sheet = DraftSheet | {
  readonly draft: null
  readonly name: string
  readonly number: string
  readonly shot: ReferenceImage
  readonly page: undefined
  readonly before: undefined
}

function Page({ shelf, shot, page, scale, name, touch }: {
  shelf: Shelf; shot: Shot; page: DraftPage | undefined; scale: number; name: string
  touch: ReturnType<typeof useTouch>['page']
}) {
  const picture = shelf.picture(shot.picture).value
  switch (picture.kind) {
    case 'here':
      return html`
        <img
          className="db-page" src=${picture.url} alt=${`${name} 시안`} decoding="sync" draggable=${false} ...${touch}
        />
        ${page && html`<${Near} key=${shot.picture} shelf=${shelf} page=${page} shot=${shot} scale=${scale} />`}`
    case 'coming':
      return html`
        <div className="db-page db-coming" role="img" aria-label=${`${name} 시안을 가져오는 중`}>
          <i style=${{ transform: `scaleX(${picture.share})` }} />
        </div>`
    case 'failed':
      return html`
        <div className="db-page db-lost">
          <p role="alert">${picture.say}</p>
          <button type="button" className="db-key" onClick=${shelf.retry}>다시 가져오기</button>
        </div>`
  }
}

/** The draft before, over the one that was made from it. */
function Earlier({ shelf, shot, scale }: { shelf: Shelf; shot: Shot; scale: number }) {
  const picture = received(shelf.picture(shot.picture))
  return picture?.kind === 'here' && html`
    <img
      className="db-earlier" src=${picture.url} alt="앞 시안" decoding="sync" draggable=${false}
      style=${{ width: shot.width * scale, height: shot.height * scale }}
    />`
}

/** Comparison sheet laid directly over the primary sheet at the same scale, clipped by curtain wipe and opacity. */
function OverlayLayer({ shelf, sheet, scale, stand }: {
  shelf: Shelf; sheet: Sheet; scale: number; stand: Stand
}) {
  let width: number
  let height: number
  let content: ReactNode = null
  if (sheet.draft === null) {
    width = sheet.shot.width
    height = sheet.shot.height
    content = html`<${ReferencePicture} image=${sheet.shot} />`
  } else {
    if (sheet.shot === undefined) return null
    width = sheet.shot.width
    height = sheet.shot.height
    const picture = received(shelf.picture(sheet.shot.picture))
    if (picture?.kind === 'here') {
      content = html`
        <img className="db-page" src=${picture.url} alt="" decoding="sync" draggable=${false} />
        ${sheet.page && html`
          <${Near} key=${sheet.shot.picture} shelf=${shelf} page=${sheet.page} shot=${sheet.shot} scale=${scale} />`}`
    }
  }
  return html`<${Curtain} stand=${stand} width=${width * scale} height=${height * scale}>${content}<//>`
}

function Curtain({ stand, width, height, children }: {
  stand: Stand; width: number; height: number; children: ReactNode
}) {
  const wipe = stand.wipe.value
  return html`
    <div
      className="db-overlay-layer" aria-hidden="true"
      style=${{
        width, height,
        clipPath: `inset(0 ${100 - wipe}% 0 0)`,
        opacity: stand.opacity.value / 100,
      }}
    >${children}</div>
    ${wipe > 0 && wipe < 100 && html`<i className="db-curtain-line" aria-hidden="true" style=${{ left: (width * wipe) / 100 }} />`}`
}

/** Curtain-wipe and onion-skin controls shown while overlay comparison mode is active. */
function OverlayControls({ stand, compare, primary }: { stand: Stand; compare: Sheet; primary: Sheet }) {
  return html`
    <div className="db-overlay-bar" role="group" aria-label="겹쳐 비교 조절">
      <span className="db-overlay-names">${compare.name} 위 · ${primary.name} 아래</span>
      <label className="db-overlay-slider">
        <span>커튼 <b>${stand.wipe.value}%</b></span>
        <input
          type="range" min="0" max="100" value=${stand.wipe.value} aria-label="커튼 분할"
          onChange=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => stand.setWipe(Number(currentTarget.value))}
        />
      </label>
      <label className="db-overlay-slider">
        <span>투명도 <b>${stand.opacity.value}%</b></span>
        <input
          type="range" min="0" max="100" value=${stand.opacity.value} aria-label="겹침 투명도"
          onChange=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => stand.setOpacity(Number(currentTarget.value))}
        />
      </label>
      <button type="button" className="db-key db-soft db-overlay-swap" onClick=${stand.swapOverlay}>앞뒤 바꾸기</button>
    </div>`
}

/** What to do on this screen, one step after the other, and the keys that go with it. The handbook opens beside it: here the
 *  person may have marked something that is not handed in yet. */
function Help({ steps, isChangeable, installationId, onClose }: {
  steps: readonly string[]; isChangeable: boolean; installationId: string; onClose: () => void
}) {
  return html`
    <aside className="db-help-popover" role="region" aria-label="쓰는 법">
      <div className="db-help-head">
        <h2>쓰는 법</h2>
        <button type="button" className="db-sign" aria-label="쓰는 법 닫기" title="닫기 (Esc)" onClick=${onClose}>
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18" /></svg>
        </button>
      </div>
      ${steps.length > 0 && html`<ol>${steps.map(step => html`<li key=${step}>${step}</li>`)}</ol>`}
      <a href=${`#${designGuideLink(installationId)}`} target="_blank" rel="noopener noreferrer">설명서 전체 보기 ↗</a>
      <h3>단축키</h3>
      <dl className="db-help-list">
        ${[...SHORTCUTS, ...(isChangeable ? CHANGING : PROPOSING)].map(([keys, label]) => html`
          <div key=${keys}>
            <dt><kbd>${keys}</kbd></dt>
            <dd>${label}</dd>
          </div>`)}
      </dl>
    </aside>`
}

/** The page of a draft, and what lies on it. */
function Drawing({ shelf, sheet, shot, scale, stand, pinning, overlay }: {
  shelf: Shelf; sheet: DraftSheet; shot: Shot; scale: number; stand: Stand; pinning: Pinning; overlay: Sheet | undefined
}) {
  const { draft, name, page, before } = sheet
  const [held, hold] = useState<string | null>(null)
  const touch = useTouch(pinning, draft, shot)
  useBench(pinning, draft)
  return html`
    <${Page} shelf=${shelf} shot=${shot} page=${page} scale=${scale} name=${name} touch=${touch.page} />
    ${overlay !== undefined && html`<${OverlayLayer} shelf=${shelf} sheet=${overlay} scale=${scale} stand=${stand} />`}
    ${before !== undefined && html`
      ${before.words.some(({ key }) => key === held) && html`<${Earlier} shelf=${shelf} shot=${before.shot} scale=${scale} />`}
      <${EarlierWords} words=${before.words} shot=${shot} scale=${scale} onHold=${hold} />`}
    <${Outlines} touch=${touch} pinning=${pinning} draft=${draft} shot=${shot} scale=${scale} />
    <${DesignPins} pinning=${pinning} draft=${draft} shot=${shot} scale=${scale} grip=${touch.grip} />`
}

/** One draft in its place. A page that is shorter than the others stays at its end while they scroll on. */
function Pane({ shelf, sheet, paneWidth, left, inert, stand, pinning, overlay, children }: {
  shelf: Shelf; sheet: Sheet; paneWidth: number; left: number; inert: boolean
  stand: Stand; pinning: Pinning; overlay?: Sheet | undefined; children: ReactNode
}) {
  const { draft, name, shot } = sheet
  const { pane, size, height } = stand
  const scale = shot === undefined ? 1 : scaleFor(pane, shot.width, size)
  const drawn = shot === undefined ? null : { width: shot.width * scale, height: shot.height * scale }
  return html`
    <figure
      className="db-pane" data-draft=${draft} aria-label=${name} inert=${inert}
      style=${{ width: paneWidth, left }}
    >
      ${shot === undefined || drawn === null
        ? html`<p className="db-sheet db-none">이 폭으로 그린 그림이 없습니다.</p>`
        : html`
          <div className="db-sheet" style=${{ ...drawn, top: Math.min(0, height - UNDER_THE_END - drawn.height) }}>
            ${sheet.draft === null
              ? html`
                <${ReferencePicture} image=${sheet.shot} />
                ${overlay !== undefined && html`<${OverlayLayer} shelf=${shelf} sheet=${overlay} scale=${scale} stand=${stand} />`}`
              : html`
                <${Drawing} shelf=${shelf} sheet=${sheet} shot=${shot} scale=${scale} stand=${stand} pinning=${pinning} overlay=${overlay} />`}
          </div>`}
      <div className="db-foot">${children}</div>
    </figure>`
}

/** Pressed, it shows the drafts at both its sides each in the other's place. */
function Seam({ stand, place, names }: { stand: Stand; place: number; names: string }) {
  return html`
    <button
      type="button" className="db-seam" aria-label=${`누르고 있는 동안 ${names} 자리 바꾸기`} title="누르고 있으면 서로 바뀝니다 (스페이스)"
      style=${{ left: stand.middle + (place + 1 - stand.seats / 2) * stand.pane }}
      ...${holding(() => stand.trade(place), stand.letGo)}
    >
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 8.5h14m0 0-4-4m4 4-4 4M20 15.5H6m0 0 4-4m-4 4 4 4" /></svg>
    </button>`
}

/** Puts a pin in the middle of what is in view of the draft that is in front, for whoever does not point with a finger. */
function SayHere({ stand, sheets, pinning }: { stand: Stand; sheets: readonly DraftSheet[]; pinning: Pinning }) {
  if (sheets.every(({ shot }) => shot === undefined)) return null
  const put = () => {
    const stage = stand.stage.current
    if (stage === null) return
    const view = stage.getBoundingClientRect(), middle = (view.left + view.right) / 2
    // Once they were moved, the one in front is the one in the middle.
    const [front] = (stand.isSettled ? sheets.slice(0, 1) : sheets).flatMap(({ draft, shot }) => {
      const box = stage.querySelector(`[data-draft="${draft}"] .db-page`)?.getBoundingClientRect()
      return shot === undefined || box === undefined ? []
        : [{ draft, shot, box, away: Math.max(box.left - middle, middle - box.right, 0) }]
    }).sort((one, other) => one.away - other.away)
    if (front === undefined) return
    const { draft, shot, box } = front
    const left = (Math.max(view.left, box.left) + Math.min(view.right, box.right)) / 2
    const top = (Math.max(view.top, box.top) + Math.min(view.bottom, box.bottom)) / 2
    const at = placeOn(shot, box, left, top)
    if (at !== null) pinning.put({ draft, ...at }, { to: 'say' })
  }
  return html`
    <button type="button" className="db-say-here" aria-label="그림에 말 남기기" title="그림에 말 남기기" onClick=${put}>
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d=${`${BUBBLE}M12 9v6M9 12h6`} /></svg>
    </button>`
}

/** Says to the styles that the panel about an element is open beside the drafts now, and how wide it is. */
export const besideDrafts = ({ hasSide }: Stand, { pointed }: Pinning) =>
  hasSide && pointed !== null ? { 'data-beside': true, style: { '--db-panel': `${PANEL}px` } } : {}

/** The comparison behind the curtain is visible but cannot take a pin. */
export const selectableSheets = ({ overlayPair, standing }: Stand) => overlayPair ? [overlayPair[1]] : standing

export function DesignStage({ shelf, sheets, tall, stand, pinning, steps, foot, children }: {
  shelf: Shelf
  sheets: readonly Sheet[]
  /** The height of the longest page, in CSS pixels. */
  tall: number
  stand: Stand
  pinning: Pinning
  /** What a person does on this screen, in that order. */
  steps: readonly string[]
  /** What holds a draft at its foot, by its turn. */
  foot: (index: number) => ReactNode
  /** What stands above the drafts. */
  children: ReactNode
}) {
  const { view, seats, width, height, pane, middle, hasSide, scale, zoom, panning, isFree, isSettled, row, overlayPair } = stand
  usePinch(stand)
  const isOverlay = overlayPair !== null
  const compareSheet = overlayPair !== null ? sheets[overlayPair[0]] : undefined
  const primaryIndex = overlayPair !== null ? overlayPair[1] : undefined
  const primarySheet = primaryIndex !== undefined ? sheets[primaryIndex] : undefined
  const seams = isSettled ? Array.from({ length: seats - 1 }, (_, place) => place) : []
  const stops = isFree ? [] : sheets.map((_, place) => place)
  const pinVisibleIndices = selectableSheets(stand)
  const pinnable = pinVisibleIndices.map(index => sheets[index]).filter((sheet): sheet is DraftSheet =>
    sheet !== undefined && sheet.draft !== null)

  // What was pointed at on a draft that has gone, in another frame, or on a hidden saved pin is out of sight.
  const { pointed, point } = pinning
  const at = pointed?.kind === 'place' ? pointed.place : pointed?.word
  const hiddenWord = stand.pinsHidden && pointed?.kind === 'word'
  const seen = !hiddenWord && (at === undefined || stand.held
    || pinVisibleIndices.some(index => {
      const sheet = sheets[index]
      return sheet?.draft === at.draft && sheet.shot?.frame === at.frame
    }))
  useEffect(() => { if (!seen) point(null) }, [seen])
  // The pin that had the focus is gone when its word was left.
  const pointing = pointed !== null
  useEffect(() => {
    const stage = stand.stage.current
    if (pointing || !stage) return
    const { activeElement, body } = stage.ownerDocument
    if (activeElement === body || activeElement === stage.closest('.db-room')) {
      stage.focus({ preventScroll: true })
    }
  }, [pointing])

  // Any edge of a draft can come to the middle of the stage. Below, that is so once the drafts have another size: whoever
  // reads down a page that fits ends at its foot.
  const mat = isFree ? width / 2 : 0
  const across = isFree ? row.width : width * sheets.length
  const below = isFree && zoom !== 'fit' ? height / 2 : 0

  const activeSingleIndex = stand.standing[0]

  return html`
    <div className="db-view" data-pins-hidden=${stand.pinsHidden ? 'true' : undefined} ...${besideDrafts(stand, pinning)}>
      ${isOverlay && compareSheet !== undefined && primarySheet !== undefined && html`
        <${OverlayControls} stand=${stand} compare=${compareSheet} primary=${primarySheet} />`}
      <div
        className="db-stage" ref=${stand.stage} onScroll=${stand.onScroll}
        data-one=${!isFree || undefined}
        data-free=${isFree || undefined}
        data-zoomed=${panning || undefined}
        data-overlay=${isOverlay || undefined}
        role="region" aria-label="시안" tabIndex=${0}
      >
        <div className="db-ground" style=${{ width: across + 2 * mat, paddingBottom: below }}>
          <header className="db-asked" style=${{ width: hasSide ? width - PANEL : width }}>${children}</header>
          <div className="db-lying" style=${{ width: across, height: tall * scale + UNDER_THE_END, marginLeft: mat }}>
            ${stops.map(place => html`<i key=${`stop-${place}`} className="db-stop" style=${{ width, left: place * width }} />`)}
            ${isOverlay && primarySheet !== undefined && primaryIndex !== undefined
              ? html`
                <${Pane}
                  key=${primarySheet.draft ?? 'reference'} shelf=${shelf} sheet=${primarySheet}
                  paneWidth=${2 * middle} left=${0} inert=${false}
                  stand=${stand} pinning=${pinning} overlay=${compareSheet}
                >${foot(primaryIndex)}<//>`
              : sheets.map((sheet, index) => {
                const place = stand.lying.indexOf(index)
                let left: number
                let paneWidth: number
                let inert: boolean
                if (view === 'alone') {
                  paneWidth = 2 * middle
                  inert = isFree && index !== activeSingleIndex
                  // Out of sight, the others are decoded, and there in the next frame when one is brought.
                  left = !isFree ? place * pane : inert ? across + (place + 1) * width : 0
                } else {
                  paneWidth = row.slot
                  left = row.lefts[place]!
                  inert = !stand.standing.includes(index)
                }
                return html`
                  <${Pane}
                    key=${sheet.draft ?? 'reference'} shelf=${shelf} sheet=${sheet}
                    paneWidth=${paneWidth} left=${left} inert=${inert}
                    stand=${stand} pinning=${pinning}
                  >${foot(index)}<//>`
              })}
          </div>
        </div>
      </div>
      ${seams.map(place => html`
        <${Seam}
          key=${place} stand=${stand} place=${place}
          names=${stand.standing.slice(place, place + 2).map(index => sheets[index]?.name).join(', ')}
        />`)}
      ${pinnable.length > 0 && html`<${SayHere} stand=${stand} sheets=${pinnable} pinning=${pinning} />`}
      ${stand.helpOpen && html`
        <${Help}
          steps=${steps} isChangeable=${pinning.tool !== null} installationId=${pinning.board.installationId} onClose=${stand.closeHelp}
        />`}
    </div>`
}
