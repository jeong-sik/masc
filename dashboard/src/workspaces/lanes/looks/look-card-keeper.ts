/** The card of a Keeper: how long its turn runs, what it does, what waits for it, its day. */

import type { ReadonlySignal } from '@preact/signals-react'
import { html } from '../../../lib/html'
import type { PictureId } from '../../../lib/picture-names'
import { chatPictureAddress } from '../../../routes/router'
import { keeperPath } from '../../../routes/paths'
import { amount as digits } from '../../../flow-views/kit/words'
import { waitingText } from '../../../flow-views/waiting'
import { DayBars, Face, TurnStatus } from './look-parts'
import type { Faces } from '../../../flow-views/open-stage'
import { directKeeper, type FlowScene, type SceneKeeper } from '../../../flow-views/scene'

/** A queue that was not read is not an empty one. What waits for its time stands in the same queue. */
const numbersOf = (keeper: SceneKeeper) => [
  { name: '대기', value: keeper.backlog === null ? null : digits(keeper.backlog) },
  ...(keeper.scheduled === null || keeper.scheduled === 0 ? [] : [{ name: '예약', value: `${keeper.scheduled}` }]),
  ...(keeper.contextPct === null ? [] : [{ name: '컨텍스트', value: `${keeper.contextPct}%` }]),
]

/** Where the work before a Keeper comes from: the flows that brought some of it, and one example of each kind there is. */
function Waits({ keeper, scene, now }: { readonly keeper: SceneKeeper; readonly scene: FlowScene; readonly now: number }) {
  const brought = (scene.flows ?? []).flatMap((flow) => {
    const receiver = flow.receivers.find(({ end }) => directKeeper(end) === keeper.name)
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

export function KeeperCard({ picture, keeper, scene, clock, until, faces }: {
  readonly picture: PictureId
  readonly keeper: SceneKeeper
  readonly scene: FlowScene
  readonly clock: ReadonlySignal<number>
  /** Up to when the Keepers were read. Null while they follow the server. */
  readonly until: number | null
  readonly faces: Faces
}) {
  const chat = chatPictureAddress({ path: keeperPath(keeper.name, 'chat'), query: {} }, picture)
  const group = scene.groups.find(({ id }) => id === keeper.group)?.name ?? keeper.group
  return html`
    <header className="lk-head">
      <${Face} name=${keeper.name} faces=${faces} />
      <div>
        <h2>${keeper.name}</h2>
        ${group !== null && html`<p className="lk-soft">${group}</p>`}
      </div>
    </header>
    <${TurnStatus} keeper=${keeper} clock=${clock} />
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
    <footer className="lk-foot"><a className="lk-link" href=${`#${chat}`}>대화 열기</a></footer>
  `
}
