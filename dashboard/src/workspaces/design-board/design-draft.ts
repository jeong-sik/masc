/** A draft beside its parent or another version of the same design. */

import { useEffect, useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import './design-draft.css'
import { formatRelativeTime } from '../../lib/format-time'
import { html } from '../../lib/html'
import { designDraftLink, designStoryLink } from '../../routes/paths'
import { navigate } from '../../routes/router'
import type { Draft, DraftPromise, MixApplied } from './design-answers'
import type { Board } from './design-board'
import { ByHandBars } from './design-by-hand-panel'
import { DesignCases } from './design-cases'
import { TakeCode } from './design-code'
import { DesignDifference } from './design-difference'
import { ElementPicker } from './design-element-picker'
import { DesignFlow } from './design-flow-editor'
import { whyNoPicture, type Lot } from './design-frames'
import { ImplementationEditor, ImplementationLink } from './design-implementation'
import { DesignAlone, DesignFrames, DesignHelpToggle, DesignPinToggle, DesignThumbs, DesignZoom } from './design-look'
import { revisionScrollTop, scaleFor } from './design-lie'
import { DesignMix } from './design-mix'
import { Note } from './design-note'
import { DesignWord } from './design-pinning'
import { ReferenceEditor, referenceOf, type Reference, type ReferenceImage } from './design-reference'
import { RevisionRequest } from './design-revision'
import { useSheets } from './design-sheets'
import { besideDrafts, DesignStage, selectableSheets } from './design-stage'
import { troubleIn, type Design } from './design-store'

const STEPS = [
  '고칠 요소를 누릅니다.',
  '「말 남기기」로 적으면 그린 Keeper에게 바로 갑니다. 「직접 고치기」에서는 옮기고 크기와 색을 바꿉니다.',
  '직접 고쳤으면 「새 시안으로 만들기」를 누릅니다. 큰 변경은 「수정 요청」으로 맡깁니다.',
]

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

// A release may only have added a record of the choice. Show its drawing once.
function versionName(design: Design, draft: number): string {
  const versions = design.releases.filter(one => one.draft === draft).map(one => one.version)
  return [`시안 ${draft}`, ...versions].join(' · ')
}

type Comparison = number | 'reference' | null

function Beside({ board, design, draft, before, compare, reference, image, onUse, initialFrame, onFlow }: {
  board: Board; design: Design; draft: Draft; before: Draft | undefined
  compare: (choice: Comparison, frame: string) => void
  reference: Reference | null; image: ReferenceImage | undefined
  onUse: (value: Reference | null, frame: string) => void
  initialFrame: string | undefined
  onFlow: (frame: string) => void
}) {
  const { installationId, shelf } = board
  const alternatives = design.drafts.filter(one => one.n !== draft.n && (one.shots.length > 0 || one.n === before?.n))
  const drafts = before === undefined ? [draft] : [before, draft]
  const lot: Lot = {
    design: design.design, order: drafts.map(({ n }) => n), shown: Object.fromEntries(drafts.map(({ n, shots }) => [n, shots])),
    isChangeable: true,
  }
  const { sheets, frames, frame, setFrame, tall, stand, pinning } = useSheets(
    board, lot, drafts.length - 1, n => ({ name: `시안 ${n}`, number: n }), image, initialFrame,
  )
  const [open, setOpen] = useState<'findings' | 'reference' | 'revision' | 'mix' | 'implementation' | 'elements' | null>(null)
  const inspecting = open === 'elements'
  const choices = selectableSheets(stand).flatMap(index => {
    const sheet = sheets[index]
    return sheet && sheet.draft !== null && sheet.shot
      ? [{ draft: sheet.draft, name: sheet.name, shot: sheet.shot }] : []
  })
  const displayed = draft.shots.find(shot => shot.frame === frame)
  const previous = before?.shots.find(shot => shot.frame === frame)
  const missing = whyNoPicture(draft)
  // Bringing the draft from beside a reference preserves the vertical
  // offset, but opening the request shortens both the heading and the stage.
  const { stage, height, pane, zoom } = stand
  useLayoutEffect(() => {
    if (open !== 'revision' || zoom !== 'fit' || !displayed) return
    const view = stage.current
    const start = view?.querySelector<HTMLElement>('.db-lying')?.offsetTop
    if (!view || start === undefined) return
    const drawing = displayed.height * scaleFor(pane, displayed.width)
    const next = revisionScrollTop(view.scrollTop, start, drawing, height)
    if (next !== view.scrollTop) view.scrollTop = next
  }, [open, stage, displayed, height, pane, zoom])

  const onDisplay = useRef<number | null>(null)
  useEffect(() => {
    onDisplay.current = draft.n
    return () => { onDisplay.current = null }
  }, [draft.n])
  /** The studio made another draft of one that was on display. A person who went elsewhere since then stays there. */
  const goTo = async (made: number, from: number) => {
    await board.store.readDesign(design.design)
    if (onDisplay.current !== draft.n) return
    setOpen(null)
    pinning.point(null)
    navigate(designDraftLink(installationId, design.design, made, { compare: from, frame }))
  }
  const picked = (n: number) => design.rounds.some(({ answer }) => answer?.answer === 'this' && answer.draft === n)
  // Somebody has chosen this one, so it is to be built next. Another is still to be changed.
  const isNext = picked(draft.n)
  const foot = (index: number) => {
    const { draft: n, name } = sheets[index]!
    return n !== null && picked(n)
      ? html`<i className="db-band" aria-hidden="true" /><span className="db-clip" data-shut="true"><small>${name}</small>이것</span>`
      : html`<span className="db-clip">${name}</span>`
  }
  return html`
    <${DesignStage} shelf=${shelf} sheets=${sheets} tall=${tall} stand=${stand} pinning=${pinning} steps=${STEPS} foot=${foot}>
      <div className="db-versions" data-writing=${open === 'revision' || undefined}
        data-inspecting=${pinning.pointed !== null || undefined}>
        <h1>${versionName(design, draft.n)}</h1>
        ${(alternatives.length > 0 || reference?.image) && html`
          <label>비교
            <select aria-label="비교할 버전" disabled=${pinning.pointed !== null || open === 'implementation'}
              value=${image ? 'reference' : before?.n ?? ''}
              onChange=${({ currentTarget: { value } }: ChangeEvent<HTMLSelectElement>) =>
                compare(value === 'reference' ? value : value === '' ? null : Number(value), frame)}>
              <option value="">이 시안만 보기</option>
              ${reference?.image && html`<option value="reference">참고 화면</option>`}
              ${alternatives.map(one => html`<option key=${one.n} value=${one.n}>${versionName(design, one.n)}</option>`)}
            </select>
          </label>`}
        <button type="button" className="db-key db-soft" aria-expanded=${open === 'reference'} disabled=${pinning.pointed !== null}
          onClick=${() => setOpen(open === 'reference' ? null : 'reference')}>
          ${open === 'reference' ? '취소' : reference ? '참고 화면 변경' : '화면 가져오기'}
        </button>
        ${reference?.link && html`<a href=${reference.link.href} title=${reference.link.href}
          aria-label=${`원본 열기 · ${reference.link.host}`} target="_blank" rel="noopener noreferrer">
          원본 열기<span className="db-link-host"> · ${reference.link.host}</span>
        </a>`}
        ${draft.implementation && html`<${ImplementationLink} value=${draft.implementation} />`}
        <button type="button" className="db-key db-soft" aria-expanded=${open === 'implementation'}
          disabled=${pinning.pointed !== null} onClick=${() => setOpen(open === 'implementation' ? null : 'implementation')}>
          ${draft.implementation ? '링크 편집' : '구현 링크 추가'}
        </button>
      </div>
      ${missing !== null && html`<p>${missing}</p>`}
      ${draft.note !== '' && html`<${Note} key=${draft.n} text=${draft.note} />`}
      <p className="db-edition">
        ${displayed && `${displayed.width}px · `}${draft.who} · ${formatRelativeTime(draft.at)}
        ${image && html`<span>참고 원본 ${image.width} × ${image.height}px</span>`}
      </p>
    <//>
    <footer className="db-beam" ...${besideDrafts(stand, pinning)}>
      <${DesignWord} pinning=${pinning} />
      ${!pinning.pointed && inspecting && html`
        <${ElementPicker} pinning=${pinning} choices=${choices} onClose=${() => setOpen(null)} />`}
      ${open === 'implementation' && html`
        <${ImplementationEditor} board=${board} design=${design.design} draft=${draft}
          hidden=${pinning.pointed !== null}
          onClose=${() => setOpen(current => current === 'implementation' ? null : current)} />`}
      ${pinning.pointed === null && open === 'reference' && html`
        <${ReferenceEditor} reference=${reference}
          onUse=${(value: Reference | null) => { setOpen(null); onUse(value, frame) }} />`}
      ${pinning.pointed === null && open === 'revision' && html`
        <${RevisionRequest} board=${board} design=${design} draft=${draft.n} reference=${reference} />`}
      ${missing === null && pinning.pointed === null && open === 'mix' && html`
        <${DesignMix}
          board=${board}
          design=${design}
          draft=${draft}
          initialDonor=${before?.n ?? null}
          onCreated=${(created: MixApplied) => goTo(created.draft, draft.n)}
        />`}
      ${missing === null && pinning.pointed === null && open === 'findings' && html`
        <${Findings} draft=${draft} />
        ${displayed?.render && html`<${DesignCases} key=${JSON.stringify([design.design, draft.n, frame, displayed.render])}
          board=${board} design=${design.design} frame=${frame} side=${{ draft: draft.n, render: displayed.render }} />`}
        ${before && previous?.render && displayed?.render && html`
          <${DesignDifference} key=${JSON.stringify([design.design, frame, before.n, previous.render, draft.n, displayed.render])}
            line=${board.line} design=${design.design} frame=${frame}
            before=${{ draft: before.n, render: previous.render }} after=${{ draft: draft.n, render: displayed.render }} />`}`}
      <${ByHandBars} pinning=${pinning} drafts=${lot.order} onKept=${goTo} />
      <div className="db-bar">
        <a className="db-sign db-back" href=${`#${designStoryLink(installationId, design.design)}`} aria-label="내력으로 돌아가기" title="내력">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" /></svg>
        </a>
        ${sheets.length > 1 && html`<${DesignThumbs} shelf=${shelf} sheets=${sheets} stand=${stand} chosen=${null} />`}
        ${!pinning.pointed && (inspecting || (open === null && choices.length > 0)) && html`
          <button type="button" className="db-key db-soft db-pick-element" aria-expanded=${inspecting}
            onClick=${() => setOpen(inspecting ? null : 'elements')}>요소 속성</button>`}
        <${DesignFrames} frames=${frames} frame=${frame} onFrame=${setFrame} />
        ${open !== 'revision' && open !== 'mix' && html`
          <${DesignAlone} stand=${stand} />
          <${DesignZoom} stand=${stand} />
          <${DesignPinToggle} stand=${stand} />
          <${DesignHelpToggle} stand=${stand} />`}
        ${pinning.pointed === null && html`
          <div className="db-revision-actions">
            ${displayed && draft.page && open === null && html`
              <button type="button" className="db-key db-soft" onClick=${() => onFlow(frame)}>동작 보기</button>`}
            ${missing === null && open !== 'revision' && html`
              <button type="button" className="db-key db-soft" aria-expanded=${open === 'findings'}
                onClick=${() => setOpen(open === 'findings' ? null : 'findings')}>
                ${open === 'findings' ? '접기' : '자세히'}
              </button>
              <button type="button" className="db-key db-soft" aria-expanded=${open === 'mix'}
                onClick=${() => setOpen(open === 'mix' ? null : 'mix')}>
                ${open === 'mix' ? '섞기 접기' : '섞기'}
              </button>
              <${TakeCode} className=${isNext ? 'db-key' : 'db-key db-soft'} board=${board} design=${design.design} draft=${draft.n} />`}
            <button type="button" className=${isNext ? 'db-key db-soft' : 'db-key'} aria-expanded=${open === 'revision'}
              onClick=${() => {
                if (open !== 'revision') stand.bring(sheets.length - 1)
                setOpen(open === 'revision' ? null : 'revision')
              }}>
              ${open === 'revision' ? '요청 접기' : '수정 요청'}
            </button>
          </div>`}
      </div>
    </footer>`
}

export function DesignDraft({ board, design: name, draft: number, initialCompare, initialFrame }: {
  board: Board; design: string; draft: number; initialCompare?: number; initialFrame?: string
}) {
  const { store, installationId } = board
  const stored = referenceOf(board, name)
  const reference = stored.value
  const [selection, setSelection] = useState<{ compared: Comparison; frame: string }>()
  const [flowFrame, setFlowFrame] = useState<string>()
  const compare = (compared: Comparison, frame: string) => setSelection({ compared, frame })
  const onUse = (next: Reference | null, frame: string) => {
    stored.value = next
    if (next?.image) compare('reference', frame)
    else if (selection?.compared === 'reference') compare(null, frame)
  }
  useEffect(() => store.watchDesign(name), [store, name])
  const known = store.design(name).value
  const drafts = known.kind === 'known' ? known.value.drafts : []
  const draft = drafts.find(({ n }) => n === number)
  const other = selection !== undefined ? selection.compared : initialCompare !== undefined ? initialCompare : draft?.from
  const frameForBeside = selection !== undefined ? selection.frame : initialFrame
  const image = other === 'reference' ? reference?.image ?? undefined : undefined
  const before = drafts.find(one => one.n === other && one.n !== number)
  const trouble = troubleIn(known)
  // A comparison can start with one pair. A saved or imported flow may
  // visit any draft, including one on a page we have not received yet.
  const canCompare = other === null || image !== undefined || before !== undefined || trouble !== undefined
  if (known.kind === 'known' && draft !== undefined && (known.whole || (flowFrame === undefined && canCompare))) {
    if (flowFrame !== undefined) return html`<${DesignFlow} board=${board}
      saveNotice="저장하면 이 시안을 읽는 Keeper와 단계별 의견도 공유합니다."
      design=${known.value} draft=${number} frame=${flowFrame} onClose=${() => setFlowFrame(undefined)} />`
    // Each set of sheets has its own scroll stops, held seam and keyboard positions.
    return html`<${Beside} key=${image ? 'reference' : before?.n ?? 'alone'} board=${board} design=${known.value}
      reference=${reference} image=${image} onUse=${onUse} initialFrame=${frameForBeside}
      draft=${draft} before=${before} compare=${compare}
      onFlow=${(frame: string) => { compare(other ?? null, frame); setFlowFrame(frame) }} />`
  }
  const say = trouble ?? (known.kind === 'known' && known.whole ? '그런 시안이 없습니다.' : null)
  return html`
    <div className="db-alone">
      ${flowFrame !== undefined && html`<button type="button" className="db-key db-soft"
        onClick=${() => setFlowFrame(undefined)}>시안으로</button>`}
      ${say === null
        ? html`<p role="status">시안을 읽고 있습니다.</p>`
        : html`
          <p role="alert">${say}</p>
          ${trouble !== undefined && html`<button type="button" className="db-key" onClick=${board.refresh}>다시 읽기</button>`}
          <a className="db-key" href=${`#${designStoryLink(installationId, name)}`}>내력</a>`}
    </div>`
}
