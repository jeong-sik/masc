/** One draft of a story, beside the one that it was made from, and what the engine found in it. */

import { useEffect, useState } from 'react'
import './design-draft.css'
import { formatRelativeTime } from '../../lib/format-time'
import { html } from '../../lib/html'
import { designStoryLink } from '../../routes/paths'
import type { Draft, DraftPromise } from './design-answers'
import type { Board } from './design-board'
import { whyNoPicture } from './design-frames'
import { DesignAlone, DesignFrames, DesignThumbs } from './design-look'
import { DesignWord } from './design-pinning'
import { useSheets } from './design-sheets'
import { DesignStage } from './design-stage'
import { troubleIn, type Design } from './design-store'

/** In the order in which they stand there. */
const PROMISES: Readonly<Record<DraftPromise['verdict'], string>> = {
  broken: '깨진 약속', not_measured: '재지 못한 약속', not_comparable: '판정하지 못한 약속', kept: '지킨 약속',
}

function Findings({ draft: { faults, promises, report } }: { draft: Draft }) {
  return html`
    <div className="db-hand db-findings" role="region" aria-label="엔진이 찾은 것" tabIndex=${0}>
      ${Object.entries(PROMISES).map(([verdict, name]) => {
        const these = promises.filter(promise => promise.verdict === verdict)
        return these.length > 0 && html`
          <section key=${verdict}>
            <h2>${name} ${these.length}개</h2>
            <ul>${these.map(({ text, say }) => html`<li key=${text}><strong>${text}</strong> ${say}</li>`)}</ul>
          </section>`
      })}
      <section>
        <h2>고칠 것 ${faults}개</h2>
        <pre>${report.join('\n')}</pre>
      </section>
    </div>`
}

function Beside({ board, design, draft }: { board: Board; design: Design; draft: Draft }) {
  const { installationId, shelf } = board
  const before = design.drafts.find(({ n }) => n === draft.from)
  const drafts = before === undefined ? [draft] : [before, draft]
  const lot = {
    design: design.design, order: drafts.map(({ n }) => n), shown: Object.fromEntries(drafts.map(({ n, shots }) => [n, shots])),
  }
  const { sheets, frames, frame, setFrame, tall, stand, pinning } = useSheets(
    board, lot, drafts.length - 1, n => ({ name: `시안 ${n}`, number: n }),
  )
  const [open, setOpen] = useState(false)
  const missing = whyNoPicture(draft)
  const picked = (n: number) => design.rounds.some(({ answer }) => answer?.answer === 'this' && answer.draft === n)
  const foot = (index: number) => {
    const { draft: n, name } = sheets[index]!
    return picked(n)
      ? html`<i className="db-band" aria-hidden="true" /><span className="db-clip" data-shut="true"><small>${name}</small>이것</span>`
      : html`<span className="db-clip">${name}</span>`
  }
  return html`
    <${DesignStage} shelf=${shelf} sheets=${sheets} tall=${tall} stand=${stand} pinning=${pinning} foot=${foot}>
      <h1>시안 ${draft.n}</h1>
      ${missing !== null && html`<p>${missing}</p>`}
      ${draft.note !== '' && html`<p>${draft.note}</p>`}
      <p>${draft.who} · ${formatRelativeTime(draft.at)}</p>
    <//>
    <footer className="db-beam">
      <${DesignWord} pinning=${pinning} />
      ${missing === null && pinning.pointed === null && open && html`<${Findings} draft=${draft} />`}
      <div className="db-bar">
        <a className="db-sign db-back" href=${`#${designStoryLink(installationId, design.design)}`} aria-label="내력으로 돌아가기" title="내력">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" /></svg>
        </a>
        ${drafts.length > 1 && html`<${DesignThumbs} shelf=${shelf} sheets=${sheets} stand=${stand} chosen=${null} />`}
        <${DesignFrames} frames=${frames} frame=${frame} onFrame=${setFrame} />
        <${DesignAlone} stand=${stand} />
        ${missing === null && html`
          <button type="button" className="db-key db-soft" aria-expanded=${open} onClick=${() => setOpen(!open)}>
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
    return html`<${Beside} board=${board} design=${known.value} draft=${draft} />`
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
