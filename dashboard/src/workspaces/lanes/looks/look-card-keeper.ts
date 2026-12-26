/** The card of a Keeper: how long its turn runs, what it does, what waits for it, its day. */

import type { ReadonlySignal } from '@preact/signals-react'
import { html } from '../../../lib/html'
import { keeperPath } from '../../../routes/paths'
import type { LaneActivity } from '../lanes-model'
import { digits, waitingText } from './look-card-words'
import { DayBars, Face, Running } from './look-parts'
import type { Faces } from './open-stage'
import type { LanesScene, SceneKeeper } from './scene'

/** In the words of the Keeper lamps (`module-lamps.ts`). */
export const ACTIVITY_WORD: Readonly<Record<LaneActivity, string>> = {
  turning: '턴 도는 중',
  idle: '턴 없음',
  resting: '모델 휴식',
  down: '멈춤',
  unobserved: '턴 안 보임',
}

/** A queue that was not read is not an empty one. What waits for its time stands in the same queue. */
const numbersOf = (keeper: SceneKeeper) => [
  { name: '대기', value: keeper.backlog === null ? null : digits(keeper.backlog) },
  ...(keeper.scheduled === null || keeper.scheduled === 0 ? [] : [{ name: '예약', value: `${keeper.scheduled}` }]),
  ...(keeper.contextPct === null ? [] : [{ name: '컨텍스트', value: `${keeper.contextPct}%` }]),
]

/** Where the work before a Keeper comes from: the flows that brought some of it, and one example of each kind there is. */
function Waits({ keeper, scene, now }: { readonly keeper: SceneKeeper; readonly scene: LanesScene; readonly now: number }) {
  const brought = (scene.flows ?? []).flatMap((flow) => {
    const receiver = flow.receivers.find(({ end }) => end.kind === 'keeper' && end.keepers.includes(keeper.name))
    const words = receiver === undefined || receiver.waiting === null ? null : waitingText(receiver, now)
    return words === null ? [] : [{ id: flow.id, name: flow.name, words, count: receiver?.waiting?.count ?? 0 }]
  }).sort((a, b) => b.count - a.count)
  if (brought.length === 0 && (keeper.queued.length === 0 || keeper.backlog === 0)) return null
  return html`
    <div className="lk-waits">
      ${keeper.queued.length > 0 && keeper.backlog !== 0 && html`<p>${keeper.queued.join(' · ')}</p>`}
      ${brought.length > 0 && html`
        <ul>${brought.map(({ id, name, words }) => html`<li key=${id}><span>${name}</span><b>${words}</b></li>`)}</ul>
      `}
    </div>
  `
}

export function KeeperCard({ keeper, scene, clock, until, faces }: {
  readonly keeper: SceneKeeper
  readonly scene: LanesScene
  readonly clock: ReadonlySignal<number>
  /** Up to when the Keepers were read. Null while they follow the server. */
  readonly until: number | null
  readonly faces: Faces
}) {
  const group = scene.groups.find(({ id }) => id === keeper.group)?.name ?? keeper.group
  return html`
    <header className="lk-head">
      <${Face} name=${keeper.name} faces=${faces} />
      <div>
        <h2>${keeper.name}</h2>
        ${group !== null && html`<p className="lk-soft">${group}</p>`}
      </div>
    </header>
    ${keeper.turnStartedAt === null
      ? html`<p className="lk-big lk-big--word">${ACTIVITY_WORD[keeper.activity]}</p>`
      : html`<${Running} since=${keeper.turnStartedAt} clock=${clock} />`}
    ${(keeper.doing !== null || keeper.task !== null) && html`
      <div className="lk-now">
        ${keeper.doing !== null && html`<p>${keeper.doing}</p>`}
        ${keeper.task !== null && html`<p className="lk-soft">${keeper.task}</p>`}
      </div>
    `}
    ${keeper.tail !== null && keeper.tail.trim() !== '' && html`<blockquote>${keeper.tail.trim()}</blockquote>`}
    <dl className="lk-numbers">
      ${numbersOf(keeper).map(({ name, value }) => html`
        <div key=${name}><dt>${name}</dt><dd>${value ?? html`<span className="lk-unknown">모름</span>`}</dd></div>
      `)}
    </dl>
    <${Waits} keeper=${keeper} scene=${scene} now=${clock.value} />
    ${keeper.turns !== null && html`<${DayBars} day=${keeper.turns} startsAt=${scene.dayStartsAt} until=${until} unit="턴" />`}
    <footer className="lk-foot"><a className="lk-link" href=${`#${keeperPath(keeper.name, 'chat')}`}>대화 열기</a></footer>
  `
}
