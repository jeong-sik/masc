/** One draft of a story, beside the one that it was made from, and what the engine found in it. */

import { useEffect, useState, type ReactNode } from 'react'
import './design-draft.css'
import { formatRelativeTime } from '../../lib/format-time'
import { html } from '../../lib/html'
import { designStoryLink } from '../../routes/paths'
import type { Draft, DraftPromise, Flaw, Since } from './design-answers'
import type { Board } from './design-board'
import { FLAWS, type Check } from './design-flaws'
import { whyNoPicture, type Frame } from './design-frames'
import { DesignAlone, DesignFrames, DesignThumbs, frameName } from './design-look'
import { DesignLoops } from './design-loops'
import { DesignWord } from './design-pinning'
import { useSheets } from './design-sheets'
import { DesignStage } from './design-stage'
import { troubleIn, type Design, type DesignStore } from './design-store'

/** In the order in which they stand there. */
const PROMISES: Readonly<Record<DraftPromise['verdict'], string>> = {
  broken: '깨진 약속', not_measured: '재지 못한 약속', not_comparable: '판정하지 못한 약속', kept: '지킨 약속',
}

const CHANGES: Readonly<Record<keyof Since, string>> = { changed: '고쳐서 바뀐 곳', unasked: '뜻밖에 바뀐 곳' }

/** What can be marked on the pages: a fault, or what a draft has otherwise than the one before it. */
type Mark = Check | keyof Since

/** Its name, and how many places it has in each frame that has any. */
interface Chip {
  readonly mark: Mark
  readonly name: string
  readonly places: Readonly<Record<string, number>>
}

const counted = <T>(at: Readonly<Record<string, T>>, count: (one: T) => number) =>
  Object.fromEntries(Object.entries(at).map(([frame, one]) => [frame, count(one)]))

const flawChips = (flaws: readonly Flaw[]): readonly Chip[] =>
  flaws.map(({ check, at }) => ({ mark: check, name: FLAWS[check], places: counted(at, spots => spots.length) }))

const changeChips = (since: Since): readonly Chip[] => (['changed', 'unasked'] as const)
  .filter(mark => Object.keys(since[mark]).length > 0)
  // What is new has a place on this draft alone, and what is gone on the one before.
  .map(mark => ({ mark, name: CHANGES[mark], places: counted(since[mark], ({ was, is }) => Math.max(was.length, is.length)) }))

/** What is marked on the pages, and the frame that it is looked at in. */
interface Marking {
  readonly frames: readonly Frame[]
  readonly frame: string
  readonly marked: Mark | null
  mark(mark: Mark | null, frame: string): void
}

/** Pressed, a chip marks its places on the page, in another frame when they are only there. */
function Chips({ chips, marking: { frames, frame, marked, mark } }: { chips: readonly Chip[]; marking: Marking }) {
  return html`
    <ul className="db-flaws">
      ${chips.map(({ mark: what, name, places }) => {
        const here = places[frame]
        const there = here === undefined ? frames.find(one => places[one.name] !== undefined) : undefined
        const where = here !== undefined ? { frame, say: `${here}군데` } : there && { frame: there.name, say: frameName(there) }
        const shown = what === marked && here !== undefined
        return html`
          <li key=${what}>
            ${where === undefined ? html`<span className="db-flaw">${name}</span>` : html`
              <button
                type="button" className="db-flaw" aria-pressed=${shown}
                onClick=${() => mark(shown ? null : what, where.frame)}
              >${name} <small>${where.say}</small></button>`}
          </li>`
      })}
    </ul>`
}

/** The studio compares two drafts when somebody opens this, and not for everybody who looks at one. */
function Changes({ store, design, draft, marking }: { store: DesignStore; design: string; draft: number; marking: Marking }) {
  useEffect(() => { void store.compare(design, draft) }, [store, design, draft])
  const since = store.since(design, draft).value
  const chips = since.kind === 'known' ? changeChips(since.value) : []
  return html`
    <section>
      <h2>앞 시안과 달라진 곳</h2>
      ${since.kind === 'unread' ? html`<p role="status">두 시안을 견주고 있습니다.</p>`
        : since.kind === 'failed' ? html`<p role="alert">${since.say}</p>`
          : chips.length > 0 ? html`<${Chips} chips=${chips} marking=${marking} />` : html`<p>따로 표시할 곳이 없습니다.</p>`}
    </section>`
}

function Findings({ draft: { faults, flaws, promises, report }, marking, children }: {
  draft: Draft; marking: Marking; children: ReactNode
}) {
  return html`
    <div className="db-hand db-findings" role="region" aria-label="엔진이 찾은 것" tabIndex=${0}>
      ${children}
      <section>
        <h2>고칠 것 ${faults}개</h2>
        ${flaws.length > 0 && html`<${Chips} chips=${flawChips(flaws)} marking=${marking} />`}
        <details>
          <summary>Keeper가 받은 보고</summary>
          <pre>${report.join('\n')}</pre>
        </details>
      </section>
      ${Object.entries(PROMISES).map(([verdict, name]) => {
        const these = promises.filter(promise => promise.verdict === verdict)
        return these.length > 0 && html`
          <section key=${verdict}>
            <h2>${name} ${these.length}개</h2>
            <ul>${these.map(({ text, say }) => html`<li key=${text}><strong>${text}</strong> ${say}</li>`)}</ul>
          </section>`
      })}
    </div>`
}

function Beside({ board, design, draft }: { board: Board; design: Design; draft: Draft }) {
  const { installationId, shelf, store } = board
  const before = design.drafts.find(({ n }) => n === draft.from)
  const drafts = before === undefined ? [draft] : [before, draft]
  const lot = {
    design: design.design, order: drafts.map(({ n }) => n), shown: Object.fromEntries(drafts.map(({ n, shots }) => [n, shots])),
  }
  const { sheets, frames, frame, setFrame, tall, stand, pinning } = useSheets(
    board, lot, drafts.length - 1, n => ({ name: `시안 ${n}`, number: n }),
  )
  const [open, setOpen] = useState(false)
  const since = store.since(design.design, draft.n).value
  const [marked, setMarked] = useState<Mark | null>(null)
  const marking: Marking = {
    frames, frame, marked,
    mark(mark, where) { setMarked(mark); setFrame(where) },
  }
  const loops = (n: number, scale: number) => {
    if (marked === 'changed' || marked === 'unasked') {
      const moved = since.kind === 'known' ? since.value[marked][frame] : undefined
      return html`<${DesignLoops} name=${CHANGES[marked]} spots=${(n === draft.n ? moved?.is : moved?.was) ?? []} scale=${scale} />`
    }
    // The same fault on the draft before shows what became of it.
    const flaw = drafts.find(one => one.n === n)?.flaws.find(({ check }) => check === marked)
    return flaw && html`<${DesignLoops} name=${FLAWS[flaw.check]} spots=${flaw.at[frame] ?? []} scale=${scale} />`
  }
  useEffect(() => {
    if (marked === null) return
    const stage = stand.stage.current
    // What is gone has a loop on the draft before alone.
    const loop = stage?.querySelector(`[data-draft="${draft.n}"] .db-loop`) ?? stage?.querySelector('.db-loop')
    loop?.scrollIntoView({ block: 'center', inline: 'nearest' })
  }, [marked, frame])
  const missing = whyNoPicture(draft)
  const picked = (n: number) => design.rounds.some(({ answer }) => answer?.answer === 'this' && answer.draft === n)
  const foot = (index: number) => {
    const { draft: n, name } = sheets[index]!
    return picked(n)
      ? html`<i className="db-band" aria-hidden="true" /><span className="db-clip" data-shut="true"><small>${name}</small>이것</span>`
      : html`<span className="db-clip">${name}</span>`
  }
  return html`
    <${DesignStage} shelf=${shelf} sheets=${sheets} tall=${tall} stand=${stand} pinning=${pinning} over=${loops} foot=${foot}>
      <h1>시안 ${draft.n}</h1>
      ${missing !== null && html`<p>${missing}</p>`}
      ${draft.note !== '' && html`<p>${draft.note}</p>`}
      <p>${draft.who} · ${formatRelativeTime(draft.at)}</p>
    <//>
    <footer className="db-beam">
      <${DesignWord} pinning=${pinning} />
      ${missing === null && pinning.pointed === null && open && html`
        <${Findings} draft=${draft} marking=${marking}>
          ${before?.state === 'drawn' && html`<${Changes} store=${store} design=${design.design} draft=${draft.n} marking=${marking} />`}
        <//>`}
      <div className="db-bar">
        <a className="db-sign db-back" href=${`#${designStoryLink(installationId, design.design)}`} aria-label="내력으로 돌아가기" title="내력">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" /></svg>
        </a>
        ${drafts.length > 1 && html`<${DesignThumbs} shelf=${shelf} sheets=${sheets} stand=${stand} chosen=${null} />`}
        <${DesignFrames} frames=${frames} frame=${frame} onFrame=${setFrame} />
        <${DesignAlone} stand=${stand} />
        ${missing === null && html`
          <button type="button" className="db-key db-soft" aria-expanded=${open} onClick=${() => { setOpen(!open); setMarked(null) }}>
            ${open ? '접기' : '자세히'}
          </button>`}
      </div>
    </footer>`
}

export function DesignDraft({ board, design: name, draft: number }: { board: Board; design: string; draft: number }) {
  const { store, installationId } = board
  useEffect(() => store.watchDesign(name), [store, name])
  const known = store.design(name).value
  const drafts = known.kind === 'known' ? known.value.drafts : []
  const draft = drafts.find(({ n }) => n === number)
  // The one that it was made from may lie on a later page of the reading. The stage opens for both, or for this one alone.
  const both = draft?.from === null || drafts.some(({ n }) => n === draft?.from)
  const trouble = troubleIn(known)
  if (known.kind === 'known' && draft !== undefined && (both || known.whole || trouble !== undefined)) {
    return html`<${Beside} key=${draft.n} board=${board} design=${known.value} draft=${draft} />`
  }
  const say = trouble ?? (known.kind === 'known' && known.whole ? '그런 시안이 없습니다.' : null)
  return html`
    <div className="db-alone">
      ${say === null
        ? html`<p role="status">시안을 읽고 있습니다.</p>`
        : html`
          <p role="alert">${say}</p>
          ${trouble !== undefined && html`<button type="button" className="db-key" onClick=${board.refresh}>다시 읽기</button>`}
          <a className="db-key" href=${`#${designStoryLink(installationId, name)}`}>내력</a>`}
    </div>`
}
