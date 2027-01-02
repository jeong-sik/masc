/** Where a person puts designs into a project: what it is called, and which designs belong to it. */

import { useEffect, useRef, useState, type ChangeEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { designBoardPath, designProjectLink } from '../../routes/paths'
import { navigate } from '../../routes/router'
import type { Card } from './design-answers'
import type { Board } from './design-board'
import { About } from './design-cards'
import { faceOf } from './design-frames'
import { Leaf, useNear } from './design-leaf'
import { troubleIn } from './design-store'

/** The studio takes no longer name for a project. */
const LONGEST_NAME = 60

/** The most designs in no project whose foundations come from each other: two at least. */
export function alikeIn(cards: readonly Card[]): readonly string[] {
  const loose = cards.filter(({ project }) => project === undefined)
  const beside = new Map(loose.map(({ design }) => [design, new Set<string>()]))
  for (const { design, wears } of loose) {
    const from = wears === undefined ? undefined : beside.get(wears)
    if (wears === undefined || from === undefined) continue
    from.add(design)
    beside.get(design)?.add(wears)
  }
  const seen = new Set<string>()
  let most: readonly string[] = []
  for (const design of beside.keys()) {
    const group: string[] = [], next = [design]
    for (let one = next.pop(); one !== undefined; one = next.pop()) {
      if (seen.has(one)) continue
      seen.add(one)
      group.push(one)
      next.push(...beside.get(one) ?? [])
    }
    if (group.length > most.length) most = group
  }
  return most.length > 1 ? most : []
}

export function DesignGather({ board, project }: { board: Board; project: string | undefined }) {
  const { installationId, line, store, shelf } = board
  const front = store.front.value
  const cards = front.kind === 'known' ? front.value.designs : []
  const isWhole = front.kind === 'known' && front.whole
  const trouble = troubleIn(front)
  const table = useRef<HTMLDivElement>(null)
  const [name, setName] = useState(project ?? '')
  /** What the person turned over, and nothing else: a design that a Keeper puts in meanwhile stays in. */
  const [turned, setTurned] = useState<ReadonlyMap<string, boolean>>(new Map())
  const [sending, setSending] = useState(false)
  const [refusal, setRefusal] = useState('')
  const isHere = useRef(false)

  useEffect(() => {
    isHere.current = true
    return () => { isHere.current = false }
  }, [])
  useEffect(() => store.watchFront(), [store])
  useNear(table, shelf)

  const inside = project === undefined ? [] : cards.filter(card => card.project === project)
  const isEmpty = (project === undefined ? cards : inside).length === 0
  const before = new Set(project === undefined ? alikeIn(cards) : inside.map(({ design }) => design))
  const isPicked = ({ design }: Card) => turned.get(design) ?? before.has(design)
  const picked = cards.filter(isPicked)
  const into = picked.filter(card => !inside.includes(card))
  const out = inside.filter(card => !isPicked(card))
  const called = name.trim()
  /** The project that is no more, when nothing is left in it. */
  const ended = inside.length > 0 && picked.length === 0 ? project : undefined
  const isSame = called === project && into.length === 0 && out.length === 0
  const isReady = !sending && !isSame && (ended !== undefined || (called !== '' && picked.length > 0))
  const isThere = ended === undefined && called !== project && cards.some(card => card.project === called)
  const moved = into.filter(card => card.project !== undefined && card.project !== called).length

  const keep = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (!isReady) return
    const change = {
      project: ended ?? called, was: project, into: into.map(({ design }) => design), out: out.map(({ design }) => design),
    }
    setSending(true)
    setRefusal('')
    const became = await line.act('arrange', change)
    if (became.kind === 'done') store.arranged(change)
    else board.refresh()
    // Whoever went on to something else stays there.
    if (!isHere.current) return
    setSending(false)
    if (became.kind !== 'done') setRefusal(became.say)
    else navigate(ended === undefined ? designProjectLink(installationId, called) : designBoardPath(installationId), { replace: true })
  }

  const back = project === undefined
    ? { link: designBoardPath(installationId), to: '볼 것으로' }
    : { link: designProjectLink(installationId, project), to: `${project} 프로젝트로` }
  const refused = refusal !== '' && html`<p role="alert">${refusal}</p>`
  return html`
    <div ref=${table} className="db-table">
      <header className="db-title db-named">
        <a className="db-sign db-back" href=${`#${back.link}`} aria-label=${`${back.to} 돌아가기`} title=${project ?? '볼 것'}>
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" /></svg>
        </a>
        <h1>${project === undefined ? '프로젝트로 묶기' : '이름·디자인 바꾸기'}</h1>
      </header>
      ${trouble !== undefined && html`
        <p role="alert">${trouble}</p>
        <button type="button" className="db-key" onClick=${board.refresh}>다시 읽기</button>`}
      ${front.kind === 'unread' && html`<p role="status">디자인을 읽고 있습니다.</p>`}
      ${isWhole && isEmpty && html`
        ${refused}
        <p role="status">${project === undefined ? '아직 디자인이 없습니다.' : '이 프로젝트에는 디자인이 없습니다.'}</p>
        <a className="db-key" href=${`#${designBoardPath(installationId)}`}>볼 것</a>`}
      ${!isEmpty && html`
        <form className="db-gather" onSubmit=${keep}>
          <label>프로젝트 이름
            <input
              type="text" autoComplete="off" maxLength=${LONGEST_NAME} placeholder="예) 동네 빵집" value=${name}
              onChange=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => setName(currentTarget.value)}
            />
          </label>
          <button type="submit" className="db-key" disabled=${!isReady}>
            ${ended !== undefined ? '프로젝트 풀기' : project === undefined ? `디자인 ${picked.length}개 묶기` : '저장'}
          </button>
          <div className="db-quiet" aria-live="polite">
            ${project === undefined && before.size > 0 && turned.size === 0 && html`<p>같은 바탕에서 이어진 디자인을 미리 골라 두었습니다.</p>`}
            ${isThere && html`<p>${project === undefined ? '이미 있는 프로젝트입니다. 거기에 넣습니다.' : '이미 있는 프로젝트입니다. 두 프로젝트가 하나로 합쳐집니다.'}</p>`}
            ${moved > 0 && html`<p>디자인 ${moved}개는 다른 프로젝트에서 옮겨 옵니다.</p>`}
            ${ended !== undefined && html`<p>프로젝트만 없어지고 디자인은 그대로 남습니다.</p>`}
            ${!isWhole && trouble === undefined && html`<p>더 있는지 확인하고 있습니다.</p>`}
          </div>
          ${refused}
        </form>
        <div className="db-designs" role="group" aria-label="프로젝트에 넣을 디자인">
          ${[...cards].sort((one, other) => Number(before.has(other.design)) - Number(before.has(one.design))).map(card => html`
            <label key=${card.design} className="db-bundle db-pick">
              <span className="db-leaves db-loose">
                <${Leaf} shelf=${shelf} shot=${faceOf(card.last)} />
                <input
                  type="checkbox" checked=${isPicked(card)}
                  onChange=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => setTurned(new Map(turned).set(card.design, currentTarget.checked))}
                />
              </span>
              <strong>${card.design}</strong>
              <${About} card=${card} away />
            </label>`)}
        </div>`}
    </div>`
}
