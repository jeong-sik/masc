/** The card of a flow: what it delivered in its day, its lines, its switch, and a line to one more Keeper. */

import type { ReadonlySignal } from '@preact/signals-react'
import { useEffect, useRef, useState, type ChangeEvent, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import { html } from '../../../lib/html'
import { isDismissEscape } from '../../../lib/keyboard'
import { patchbayPath } from '../../../routes/paths'
import { formatRelativeTimeKo } from '../../../patchbay/patchbay-model'
import type { LaneMoves } from './lane-moves'
import type { FlowChoice } from './look-filters'
import { KeeperChooser } from './look-keeper-chooser'
import { GONE, lostText, ownerText, silentText } from './look-card-words'
import { amount as digits } from '../../../flow-views/kit/words'
import { flowWaitingText, lineWaitingText } from '../../../flow-views/waiting'
import { DayBars, Face, momentOf } from './look-parts'
import type { LineOrder } from '../../../flow-views/line-order'
import type { Faces } from '../../../flow-views/open-stage'
import { isGone, type FlowScene, type SceneEnd, type SceneFlow, type SceneLine } from '../../../flow-views/scene'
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

function LineRow({ line, faces, now, counts, showLastDelivery, leaving, onUnplug }: {
  readonly showLastDelivery: boolean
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
        <span className="lk-soft">${line.events.map(event => event.title).join(' · ')}</span>
        ${showLastDelivery && line.lastAt !== null && html`<span className="lk-soft">마지막 전달 ${momentOf(line.lastAt, now)}</span>`}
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

/** The picture sets the order on opening. Existing lines keep their place across
 * new readings so the button under a hand continues to act on the same address. */
function useSteadyLines(lines: readonly SceneLine[], order: LineOrder): readonly (readonly [SceneLine, ...SceneLine[]])[] {
  const places = useRef(new Map<string, number>())
  const additions = lines.filter(line => !places.current.has(line.id))
  for (const line of additions.sort(order.compare)) places.current.set(line.id, places.current.size)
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

function nameOf(end: SceneEnd) {
  if (end.kind === 'group') return end.title + ' (그룹)'
  if (isGone(end)) return end.title + ' (' + GONE + ')'
  return end.title
}

/** The end, not a row index or the first current member, is the unit the
 * planner can move. It asks which cables to take when several end there. */
function MoveReceiver({ flow, scene, faces, moves, close }: {
  readonly flow: SceneFlow
  readonly scene: FlowScene
  readonly faces: Faces
  readonly moves: LaneMoves
  readonly close: () => void
}) {
  const [selected, select] = useState(() => flow.receivers.length === 1 ? flow.receivers[0]?.end.key ?? '' : '')
  const control = useRef<HTMLSelectElement>(null)
  const ends = flow.receivers.map(r => r.end)
  const current = ends.find(end => end.key === selected)
  const counts = new Map<string, number>()
  for (const end of ends) counts.set(nameOf(end), (counts.get(nameOf(end)) ?? 0) + 1)
  const grip = current ? { kind: 'end' as const, flow: flow.id, end: current.key } : null
  useEffect(() => {
    if (!current) { select(''); control.current?.focus() }
  }, [current])
  return html`
    <div className="lk-chooser">
      <label className="lk-from-end">
        현재 받는 곳
        <select
          className="lk-field"
          ref=${control}
          value=${current?.key ?? ''}
          onChange=${(e: ChangeEvent<HTMLSelectElement>) => select(e.currentTarget.value)}
          onKeyDown=${(e: ReactKeyboardEvent) => {
            if (isDismissEscape(e)) { e.preventDefault(); close() }
          }}
        >
          <option value="" disabled>받는 곳 선택</option>
          ${ends.map(end => {
            const label = nameOf(end)
            const unique = counts.get(label) === 1
            return html`<option key=${end.key} value=${end.key}>${unique ? label : label + ' · ' + end.key}</option>`
          })}
        </select>
      </label>
      ${grip === null
        ? html`<footer className="lk-foot"><button type="button" className="lk-quiet" onClick=${close}>취소</button></footer>`
        : html`
          <${KeeperChooser}
            key=${grip.end}
            label="옮겨 받을 Keeper"
            autoFocus=${ends.length === 1}
            keepers=${scene.keepers}
            faces=${faces}
            refusal=${(keeper: string) => moves.refusal(grip, keeper)}
            onChoose=${(keeper: string) => { close(); moves.move(grip.flow, grip.end, keeper) }}
            onClose=${close}
          />
        `}
    </div>
  `
}

export function FlowCard({ flow, scene, clock, until, faces, moves, canWrite, said, order: initial, onFilter, filtered }: {
  readonly onFilter?: (mode: FlowChoice) => void
  readonly filtered?: boolean
  readonly order: LineOrder
  readonly flow: SceneFlow
  readonly scene: FlowScene
  readonly clock: ReadonlySignal<number>
  /** Up to when the flows were read. Null while they follow the server. */
  readonly until: number | null
  readonly faces: Faces
  readonly moves: LaneMoves
  readonly canWrite: boolean
  /** Which words about this flow the screen said last. */
  readonly said: number | null
}) {
  const [choosing, setChoosing] = useState<'connect' | 'move' | null>(null)
  const chose = useRef(choosing)
  const choose = useRef<HTMLButtonElement>(null)
  const change = useRef<HTMLButtonElement>(null)
  useEffect(() => {
    if (chose.current && !choosing) {
      const opener = chose.current === 'move' ? change : choose
      opener.current?.focus({ preventScroll: true })
    }
    chose.current = choosing
  }, [choosing])
  const [leaving, setLeaving] = useState<string | null>(null)
  useEffect(() => { if (said !== null) setLeaving(null) }, [said])
  const now = clock.value
  const last = formatRelativeTimeKo(flow.lastAt, now)
  const waiting = flowWaitingText(flow, now)
  const owner = ownerText(flow)
  const [order] = useState(initial)
  const senders = useSteadyLines(flow.lines, order)
  // What it delivered went over some line, also where none of its lines could be read.
  const hasLines = flow.lines.length > 0 || (flow.delivered ?? 0) > 0
  const counts = flow.lines.length > 1 && flow.lines.some((line) => line.delivered !== null || line.waiting !== null)
  const laying = scene.laying.filter((line) => line.flow === flow.id)
  // Rules alone have no switch: off, they would stop without a word on this screen.
  const mayChange = canWrite && flow.canChange && hasLines
  const mayMove = mayChange && flow.receivers.length > 0
  useEffect(() => {
    if (!mayChange || (choosing === 'move' && !mayMove)) setChoosing(null)
  }, [mayChange, mayMove, choosing])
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
    ${onFilter && choosing === null && html`
      <div className="lk-filter-actions" role="group" aria-label="내 그림에서">
        <button type="button" className="lk-quiet" onClick=${() => onFilter('only')}>이것만 보기</button>
        <button type="button" className="lk-quiet" onClick=${() => onFilter('hide')}>숨기기</button>
        ${filtered && html`<small className="lk-soft">보이는 연결만 집계합니다.${flow.canChange && ' 그림에서 편집하려면 필터를 초기화하세요.'}</small>`}
      </div>
    `}
    ${choosing === 'move' && mayMove
      ? html`<${MoveReceiver} flow=${flow} scene=${scene} faces=${faces} moves=${moves} close=${() => setChoosing(null)} />`
      : choosing === 'connect' && mayChange
      ? html`
          <${KeeperChooser}
            label="이을 Keeper"
            keepers=${scene.keepers}
            faces=${faces}
            refusal=${(keeper: string) => moves.refusal({ kind: 'flow', id: flow.id }, keeper)}
            onChoose=${(keeper: string) => { setChoosing(null); moves.connect({ kind: 'flow', id: flow.id }, keeper) }}
            onClose=${() => setChoosing(null)}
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
              ${flow.lines.length > 1 && html`<p className="lk-soft" title="카드를 열었을 때의 순서입니다">보낸 곳별 · ${order.label}</p>`}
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
                        showLastDelivery=${order.showLastDelivery === true && flow.lines.length > 1}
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
            ${mayChange && html`<button ref=${choose} type="button" className="lk-press" onClick=${() => setChoosing('connect')}>Keeper 잇기</button>`}
            ${mayMove && html`<button ref=${change} type="button" className="lk-quiet" onClick=${() => setChoosing('move')}>받는 곳 옮기기</button>`}
            <a className="lk-link" href=${`#${patchbayPath(flow.id)}`}>패치베이에서 열기</a>
          </footer>
        `}
  `
}
