/** The drafts as they stand before the person. One box scrolls them all, so each is at the same place of its page. */

import { useEffect, useState, type MouseEvent, type ReactNode } from 'react'
import './design-stage.css'
import { html } from '../../lib/html'
import type { Shot } from './design-answers'
import { scaleFor } from './design-lie'
import type { Shelf } from './design-pictures'
import { DesignPins, EarlierWords, holding, placeOn, wordsOn, type Pinning } from './design-pinning'
import type { Left } from './design-pins'
import type { Stand } from './design-stand'

/** Under the end of a page there is room for the clip, so that nothing of the page stays behind it. */
const UNDER_THE_END = 88

/** What lies over the page of a draft that is drawn at this scale. */
type Over = (draft: number, scale: number) => ReactNode

/** One draft on the stage. */
export interface Sheet {
  readonly draft: number
  /** How it is called here, and the number that stands for that where there is little room. */
  readonly name: string
  readonly number: number
  /** Its page in the frame on display. */
  readonly shot: Shot | undefined
  /** What was said of the draft that it was made from, and the page of that one in the same frame. */
  readonly before: { readonly words: readonly Left[]; readonly shot: Shot } | undefined
}

function Page({ shelf, shot, name, onTouch }: {
  shelf: Shelf; shot: Shot; name: string; onTouch: (event: MouseEvent<HTMLElement>) => void
}) {
  const picture = shelf.picture(shot.picture).value
  switch (picture.kind) {
    case 'here':
      return html`
        <img
          className="db-page" src=${picture.url} alt=${`${name} 시안`} decoding="sync" draggable=${false} onClick=${onTouch}
        />`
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
  const picture = shelf.picture(shot.picture).value
  return picture.kind === 'here' && html`
    <img
      className="db-earlier" src=${picture.url} alt="앞 시안" decoding="sync" draggable=${false}
      style=${{ width: shot.width * scale, height: shot.height * scale }}
    />`
}

/** One draft in its place. A page that is shorter than the others stays at its end while they scroll on. */
function Pane({ shelf, sheet: { draft, name, shot, before }, place, stand, pinning, over, children }: {
  shelf: Shelf; sheet: Sheet; place: number; stand: Stand; pinning: Pinning; over: Over | undefined; children: ReactNode
}) {
  const [held, hold] = useState<string | null>(null)
  const { seats, pane, width, height } = stand
  const scale = shot === undefined ? 1 : scaleFor(pane, shot.width)
  const drawn = shot === undefined ? null : { width: shot.width * scale, height: shot.height * scale }
  // The drafts that do not stand lie beyond the right edge: decoded, and there in the next frame when one is brought.
  const left = place < seats ? (width - seats * pane) / 2 + place * pane : width + (place - seats) * pane
  return html`
    <figure
      className="db-pane" data-draft=${draft} aria-label=${name} inert=${seats > 1 && place >= seats}
      style=${{ width: pane, left: seats === 1 ? place * pane : left }}
    >
      ${shot === undefined || drawn === null
        ? html`<p className="db-sheet db-none">이 폭으로 그린 그림이 없습니다.</p>`
        : html`
          <div className="db-sheet" style=${{ ...drawn, top: Math.min(0, height - UNDER_THE_END - drawn.height) }}>
            <${Page}
              shelf=${shelf} shot=${shot} name=${name}
              onTouch=${({ currentTarget, clientX, clientY }: MouseEvent<HTMLElement>) => {
                const at = placeOn(shot, currentTarget.getBoundingClientRect(), clientX, clientY)
                if (at !== null) pinning.point({ kind: 'place', place: { draft, frame: shot.frame, ...at } })
              }}
            />
            ${before !== undefined && html`
              ${before.words.some(({ key }) => key === held) && html`<${Earlier} shelf=${shelf} shot=${before.shot} scale=${scale} />`}
              <${EarlierWords} words=${before.words} shot=${shot} scale=${scale} onHold=${hold} />`}
            ${over?.(draft, scale)}
            <${DesignPins} pinning=${pinning} draft=${draft} shot=${shot} scale=${scale} />
          </div>`}
      <div className="db-foot">${children}</div>
    </figure>`
}

/** Pressed, it shows the drafts at both its sides each in the other's place. */
function Seam({ stand, place, names }: { stand: Stand; place: number; names: string }) {
  return html`
    <button
      type="button" className="db-seam" aria-label=${`누르고 있는 동안 ${names} 자리 바꾸기`} title="누르고 있으면 서로 바뀝니다 (스페이스)"
      style=${{ left: (stand.width - stand.seats * stand.pane) / 2 + (place + 1) * stand.pane }}
      ...${holding(() => stand.trade(place), stand.letGo)}
    >
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 8.5h14m0 0-4-4m4 4-4 4M20 15.5H6m0 0 4-4m-4 4 4 4" /></svg>
    </button>`
}

/** Two pins that are nearer to each other than this, on the screen, cover each other's tags. */
const TAG = { width: 160, height: 48 }

/** Heights to try between these two, from the middle outwards. */
function* outwards(top: number, bottom: number): Generator<number> {
  const middle = (top + bottom) / 2
  yield middle
  for (let off = TAG.height; middle - off > top; off += TAG.height) yield* [middle + off, middle - off]
}

/** Puts a pin in the middle of what is in view of a draft, or near it where one is, for whoever does not point with a
 *  finger. */
function Cushion({ stand, sheet, pinning }: { stand: Stand; sheet: Sheet; pinning: Pinning }) {
  const { draft, shot } = sheet
  if (shot === undefined) return null
  const put = () => {
    const view = stand.stage.current?.getBoundingClientRect()
    const box = stand.stage.current?.querySelector(`[data-draft="${draft}"] .db-page`)?.getBoundingClientRect()
    if (view === undefined || box === undefined) return
    const left = (box.left + box.right) / 2, scale = box.width / shot.width
    const taken = wordsOn(pinning.words, draft, shot.frame).filter(({ x }) => Math.abs(box.left + x * scale - left) < TAG.width)
    const heights = [...outwards(Math.max(view.top, box.top), Math.min(view.bottom, box.bottom))]
    const free = heights.find(height => taken.every(({ y }) => Math.abs(box.top + y * scale - height) >= TAG.height))
    const at = placeOn(shot, box, left, free ?? heights[0]!)
    if (at !== null) pinning.point({ kind: 'place', place: { draft, frame: shot.frame, ...at } })
  }
  return html`
    <button type="button" className="db-cushion" aria-label="그림에 말 남기기" title="그림에 말 남기기" onClick=${put}>
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M18.5 5.5a3 3 0 1 1-6 0 3 3 0 0 1 6 0zM13.6 7.8 5 20" /></svg>
    </button>`
}

export function DesignStage({ shelf, sheets, tall, stand, pinning, over, foot, children }: {
  shelf: Shelf
  sheets: readonly Sheet[]
  /** The height of the longest page, in CSS pixels. */
  tall: number
  stand: Stand
  pinning: Pinning
  over?: Over
  /** What holds a draft at its foot, by its turn. */
  foot: (index: number) => ReactNode
  /** What stands above the drafts. */
  children: ReactNode
}) {
  const { seats, width, scale } = stand
  const seams = Array.from({ length: seats - 1 }, (_, place) => place)
  const stops = seats === 1 ? sheets.map((_, place) => place) : []
  const front = sheets[stand.standing[0]!]

  // What was pointed at on a draft that has gone, or in another frame, is out of sight.
  const { pointed, point } = pinning
  const at = pointed?.kind === 'place' ? pointed.place : pointed?.word
  const seen = at === undefined || stand.held
    || stand.standing.some(index => sheets[index]?.draft === at.draft && sheets[index]?.shot?.frame === at.frame)
  useEffect(() => { if (!seen) point(null) }, [seen])
  // The pin that had the focus is gone when its word was left.
  const pointing = pointed !== null
  useEffect(() => {
    if (!pointing && document.activeElement === document.body) stand.stage.current?.focus({ preventScroll: true })
  }, [pointing])
  return html`
    <div className="db-view">
      <div
        className="db-stage" ref=${stand.stage} onScroll=${stand.onScroll} data-one=${seats === 1 || undefined}
        role="region" aria-label="시안" tabIndex=${0}
      >
        <div className="db-ground" style=${{ width: seats === 1 ? width * sheets.length : width }}>
          <header className="db-asked" style=${{ width }}>${children}</header>
          <div className="db-lying" style=${{ height: tall * scale + UNDER_THE_END }}>
            ${stops.map(place => html`<i key=${`stop-${place}`} className="db-stop" style=${{ width, left: place * width }} />`)}
            ${sheets.map((sheet, index) => html`
              <${Pane}
                key=${sheet.draft} shelf=${shelf} sheet=${sheet} place=${stand.lying.indexOf(index)} stand=${stand} pinning=${pinning}
                over=${over}
              >${foot(index)}<//>`)}
          </div>
        </div>
      </div>
      ${seams.map(place => html`
        <${Seam}
          key=${place} stand=${stand} place=${place}
          names=${stand.standing.slice(place, place + 2).map(index => sheets[index]?.name).join(', ')}
        />`)}
      ${front !== undefined && html`<${Cushion} stand=${stand} sheet=${front} pinning=${pinning} />`}
    </div>`
}
