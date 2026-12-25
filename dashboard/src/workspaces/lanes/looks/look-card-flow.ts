/** The card of a flow: what it delivered in its day, its lines, its switch, and a line to one more Keeper. */

import type { ReadonlySignal } from '@preact/signals-react'
import { useEffect, useRef, useState } from 'react'
import { html } from '../../../lib/html'
import { patchbayPath } from '../../../routes/paths'
import { formatRelativeTimeKo } from '../patchbay-model'
import type { LaneMoves } from './lane-moves'
import { KeeperChooser } from './look-keeper-chooser'
import { digits, flowWaitingText, GONE, lineWaitingText, lostText, ownerText, silentText } from './look-card-words'
import { DayBars, Face } from './look-parts'
import type { Faces } from './open-stage'
import { isGone, type LanesScene, type SceneFlow, type SceneLine } from './scene'
import './look-card-flow.css'

/** How many members of a group show their face on its line. */
const GROUP_FACES = 3

function LineCount({ line, now }: { readonly line: SceneLine; readonly now: number }) {
  const waiting = lineWaitingText(line, now)
  return html`
    <span className="lk-line-count">
      ${line.delivered === null ? html`<span className="lk-soft">전달 모름</span>` : html`<b>${digits(line.delivered)}</b>`}
      ${waiting !== null && html`<span className=${line.waiting === null ? 'lk-soft' : undefined}>${waiting}</span>`}
    </span>
  `
}

function LineRow({ line, faces, now, counts, leaving, onUnplug }: {
  readonly line: SceneLine
  readonly faces: Faces
  readonly now: number
  /** False when the head of the card says the same numbers already. */
  readonly counts: boolean
  /** It is being taken out. */
  readonly leaving: boolean
  /** Null when the reader may not take it out. */
  readonly onUnplug: (() => void) | null
}) {
  const silent = silentText(line)
  return html`
    <li data-leaving=${leaving || undefined}>
      <span className="lk-faces">
        ${line.to.keepers.slice(0, GROUP_FACES).map((name) => html`<${Face} key=${name} name=${name} faces=${faces} />`)}
      </span>
      <span className="lk-line-words">
        <strong>${line.to.title}</strong>
        <span className="lk-soft">${line.carries.join(' · ')}</span>
        ${silent !== null && html`<span className="lk-still">${silent}</span>`}
        ${line.lost !== null
          ? html`<span className="lk-lost">${lostText(line, line.lost, counts ? now : null)}</span>`
          : isGone(line.to) && html`<span className="lk-lost">${GONE}</span>`}
      </span>
      ${counts && html`<${LineCount} line=${line} now=${now} />`}
      ${onUnplug !== null && html`
        <button type="button" className="lk-unplug" aria-label=${`${line.from.title}에서 ${line.to.title}까지 떼기`} disabled=${leaving} onClick=${onUnplug}>떼기</button>
      `}
    </li>
  `
}

/** The busiest line first, as in the picture. A line keeps its place while the card is open: a hand may be on its button. */
function useSteadyLines(lines: readonly SceneLine[]): readonly (readonly [SceneLine, ...SceneLine[]])[] {
  const places = useRef(new Map<string, number>())
  for (const line of [...lines].sort((a, b) => (b.delivered ?? 0) - (a.delivered ?? 0))) {
    if (!places.current.has(line.id)) places.current.set(line.id, places.current.size)
  }
  const placeOf = (line: SceneLine) => places.current.get(line.id) ?? 0
  const groups = new Map<string, [SceneLine, ...SceneLine[]]>()
  for (const line of [...lines].sort((a, b) => placeOf(a) - placeOf(b))) {
    const group = groups.get(line.from.key)
    if (group === undefined) groups.set(line.from.key, [line])
    else group.push(line)
  }
  return [...groups.values()]
}

/** Stands where the hand put it until the server has answered. */
function FlowSwitch({ flow, moves }: { readonly flow: SceneFlow; readonly moves: LaneMoves }) {
  const on = moves.switching.value.get(flow.id) ?? flow.on
  return html`
    <button
      type="button"
      role="switch"
      className="lk-switch"
      aria-checked=${on}
      aria-label=${`${flow.name} 흐름`}
      onClick=${() => moves.switchFlow(flow.id, !on)}
    ><span aria-hidden="true"></span></button>
  `
}

export function FlowCard({ flow, scene, clock, until, faces, moves, canWrite, said }: {
  readonly flow: SceneFlow
  readonly scene: LanesScene
  readonly clock: ReadonlySignal<number>
  /** Up to when the flows were read. Null while they follow the server. */
  readonly until: number | null
  readonly faces: Faces
  readonly moves: LaneMoves
  readonly canWrite: boolean
  /** Which words about this flow the screen said last. */
  readonly said: number | null
}) {
  const [choosing, setChoosing] = useState(false)
  const chose = useRef(false)
  const choose = useRef<HTMLButtonElement>(null)
  useEffect(() => {
    if (chose.current && !choosing) choose.current?.focus({ preventScroll: true })
    chose.current = choosing
  }, [choosing])
  const [leaving, setLeaving] = useState<string | null>(null)
  useEffect(() => { if (said !== null) setLeaving(null) }, [said])
  const now = clock.value
  const last = formatRelativeTimeKo(flow.lastAt, now)
  const waiting = flowWaitingText(flow, now)
  const owner = ownerText(flow)
  const senders = useSteadyLines(flow.lines)
  // What it delivered went over some line, also where none of its lines could be read.
  const hasLines = flow.lines.length > 0 || (flow.delivered ?? 0) > 0
  const counts = flow.lines.length > 1 && flow.lines.some((line) => line.delivered !== null || line.waiting !== null)
  const laying = scene.laying.filter((line) => line.flow === flow.id)
  // Rules alone have no switch: off, they would stop without a word on this screen.
  const mayChange = canWrite && flow.canChange && hasLines
  return html`
    <header className="lk-head">
      <div>
        <h2>${flow.name}</h2>
        ${owner !== null && html`<p className="lk-owner">${owner}</p>`}
        ${flow.description !== '' && html`<p className="lk-soft lk-about">${flow.description}</p>`}
      </div>
      ${mayChange
        ? html`<${FlowSwitch} flow=${flow} moves=${moves} />`
        : !flow.on && hasLines && html`<p className="lk-off">꺼짐</p>`}
    </header>
    ${choosing
      ? html`
          <${KeeperChooser}
            keepers=${scene.keepers}
            faces=${faces}
            refusal=${(keeper: string) => moves.refusal({ kind: 'flow', id: flow.id }, keeper)}
            onChoose=${(keeper: string) => { setChoosing(false); moves.connect({ kind: 'flow', id: flow.id }, keeper) }}
            onClose=${() => setChoosing(false)}
          />
        `
      : html`
          ${!hasLines
            ? html`<p className="lk-big lk-big--word">${flow.holdsRules ? `승인 규칙 ${flow.on ? '켜짐' : '꺼짐'}` : '선 없음'}</p>`
            : flow.delivered === null
              ? html`<p className="lk-big lk-big--word">전달 모름</p>`
              : html`<p className="lk-big" data-off=${!flow.on || undefined}><span>${digits(flow.delivered)}<small>건</small></span></p>`}
          ${hasLines && (last !== null || waiting !== null || flow.lost !== null) && html`
            <p className="lk-now">
              ${flow.lost !== null && html`<span className="lk-lost">${formatRelativeTimeKo(flow.lost.at, now)} 전하지 못함</span>`}
              ${last !== null && html`<span>마지막 전달 ${last}</span>`}
              ${waiting !== null && html`<span>${waiting}</span>`}
            </p>
          `}
          ${flow.day !== null && hasLines && html`<${DayBars} day=${flow.day} startsAt=${scene.dayStartsAt} until=${until} unit="건" totalShown=${true} />`}
          ${(hasLines || laying.length > 0) && html`
            <div className="lk-lines">
              ${senders.map((lines) => html`
                <section key=${lines[0].from.key}>
                  <h3>${lines[0].from.title}</h3>
                  <ul>
                    ${lines.map((line) => html`
                      <${LineRow}
                        key=${line.id}
                        line=${line}
                        faces=${faces}
                        now=${now}
                        counts=${counts}
                        leaving=${leaving === line.id}
                        onUnplug=${mayChange ? () => { setLeaving(line.id); moves.unplug(flow.id, line.from.key, line.to.key) } : null}
                      />
                    `)}
                  </ul>
                </section>
              `)}
              ${laying.map(({ keeper }) => html`
                <p key=${keeper} className="lk-laying"><${Face} name=${keeper} faces=${faces} /><strong>${keeper}</strong><span>잇는 중</span></p>
              `)}
            </div>
          `}
          <footer className="lk-foot">
            ${mayChange && html`<button ref=${choose} type="button" className="lk-press" onClick=${() => setChoosing(true)}>Keeper 잇기</button>`}
            <a className="lk-link" href=${`#${patchbayPath(flow.id)}`}>패치베이에서 열기</a>
          </footer>
        `}
  `
}
