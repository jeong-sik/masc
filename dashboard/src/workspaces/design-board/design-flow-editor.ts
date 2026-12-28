import { useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import type { Board } from './design-board'
import { FLOW_FORMAT, outcome, type FlowFile, type FlowMotion, type FlowStep } from './design-flow'
import { downloadFlow, useFlowLibrary } from './design-flow-library'
import { useFlowPlayer } from './design-flow-player'
import { FlowPreview } from './design-flow-preview'
import type { Design } from './design-store'
import './design-flow.css'

interface Props {
  readonly board: Pick<Board, 'line' | 'shelf'>
  readonly design: Design
  readonly draft: number
  readonly frame: string
  readonly saveNotice: string
  readonly onClose: () => void
}

type Library = ReturnType<typeof useFlowLibrary>
type Player = ReturnType<typeof useFlowPlayer>

function Transport({ player: p, hasSteps, busy }: { player: Player; hasSteps: boolean; busy: boolean }) {
  const playing = p.mode === 'playing'
  return html`<div className="db-flow-row db-flow-transport">
    <button type="button" className="db-key db-soft" onClick=${() => p.back(0)}
      disabled=${busy || !hasSteps && !p.error && !p.pending}>처음</button>
    <button type="button" className="db-key db-soft" aria-label="이전 단계"
      disabled=${busy || !p.pending && p.cursor === 0} onClick=${p.previous}>이전</button>
    <button type="button" className="db-key" disabled=${busy || !hasSteps || !playing && (!!p.pending || !p.loaded && !p.error)}
      onClick=${p.play}>${playing ? '멈춤' : p.ended ? '다시 재생' : '재생'}</button>
    <button type="button" className="db-key db-soft" aria-label="다음 단계" disabled=${busy || p.ended || !p.loaded}
      onClick=${p.forward}>다음</button>
    <select value=${p.speed} aria-label="재생 속도" onChange=${(e: ChangeEvent<HTMLSelectElement>) => p.setSpeed(Number(e.currentTarget.value))}>
      ${[0.5, 1, 1.5, 2].map(speed => html`<option key=${speed} value=${speed}>${speed}×</option>`)}
    </select>
  </div>`
}

function NextDraft({ player, drafts, busy }: { player: Player; drafts: readonly number[]; busy: boolean }) {
  const [motion, setMotion] = useState<FlowMotion>('fade')
  const link = player.link
  if (!link) return null
  return html`<div className="db-flow-link" role="group" aria-label="다음 시안">
    <strong>‘${link.label}’을 누르면 어디로 갈까요?</strong>
    ${drafts.length ? html`<div className="db-flow-row">
      <select value=${motion} aria-label="전환 효과" onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
        const next = e.currentTarget.value
        if (next === 'slide' || next === 'fade' || next === 'cut') setMotion(next)
      }}>
        <option value="fade">서서히</option><option value="slide">밀기</option><option value="cut">바로</option>
      </select>
      ${drafts.map(n => html`<button type="button" className="db-key" key=${n} disabled=${busy}
        onClick=${() => player.connect(n, motion)}>시안 ${n}</button>`)}
    </div>` : html`<p>같은 크기로 그린 다음 시안이 필요합니다.</p>`}
    <button type="button" className="db-key db-soft" onClick=${player.cancelLink}>취소</button>
  </div>`
}

function Room({ config, library: lib }: { config: Props; library: Library }) {
  const { design, draft, frame: initial, board, onClose } = config
  const { selection: { loaded, imported }, busy, entries } = lib
  const frame = loaded?.flow.frame ?? initial
  const [name, setName] = useState(loaded?.flow.name ?? '')
  const [base, setBase] = useState(loaded && { name: loaded.flow.name, revision: loaded.revision })
  const [steps, setSteps] = useState<readonly FlowStep[]>(loaded?.flow.steps ?? [])
  const [dirty, changed] = useState(imported)
  const file = useRef<HTMLInputElement>(null)
  const p = useFlowPlayer(draft, steps, step => { setSteps(list => [...list, step]); changed(true) })
  const here = design.drafts.find(d => d.n === p.page)
  const shot = here?.shots.find(s => s.frame === frame)
  const pages = design.drafts.filter(d => d.page && d.n !== p.page && d.shots.some(s => s.frame === frame))
  const recording = p.mode === 'recording'
  const playing = p.mode === 'playing'
  const current = steps[p.cursor - 1]
  const [first, ...rest] = steps
  const title = name.trim()
  const revision = base?.name === title ? base.revision : 0
  const data: FlowFile | null = title && first
    ? { revision, flow: { format: FLOW_FORMAT, design: design.design, frame, draft, name: title, steps: [first, ...rest] } } : null
  function discard() {
    return !dirty || window.confirm('저장하지 않은 동작과 의견을 닫을까요?')
  }
  function open(item: File | undefined) {
    if (!item || !discard()) return
    p.pause()
    void lib.open(item)
  }
  function save() {
    if (!data) return
    p.pause()
    void lib.save(data, number => {
      setBase({ name: title, revision: number })
      setName(title)
      changed(false)
    })
  }
  const locked = busy || !!p.pending
  const updateNote = (text: string) => {
    setSteps(list => list.map((s, index): FlowStep => index === p.cursor - 1 ? { ...s, comment: text.trim() ? text : undefined } : s))
    changed(true)
  }
  return html`<section className="db-flow" aria-label="시안 동작">
    <header className="db-flow-row">
      <button type="button" className="db-key db-soft" disabled=${busy} onClick=${() => { if (discard()) onClose() }}>시안으로</button>
      <h1>동작 · 시안 ${p.page}</h1><span>${frame}</span>
      <select aria-label="저장한 동작" value="" disabled=${busy}
        onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
          const entry = entries[event.currentTarget.selectedIndex - 1]
          if (entry && discard()) { p.pause(); void lib.open(entry) }
        }}>
        <option value="">저장한 동작 (${entries.length})</option>
        ${entries.map((e, i) => html`<option key=${i} value=${i}>${e.name} · ${e.revision}판</option>`)}
      </select>
      <button type="button" className="db-key db-soft" aria-label="목록 갱신" title="목록 갱신"
        disabled=${busy} onClick=${lib.reload}>
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M20 10a8 8 0 1 0-1.2 6M20 4v6h-6" /></svg>
      </button>
      <button type="button" className="db-key db-soft" disabled=${busy}
        onClick=${() => { if (discard()) lib.replace() }}>새 기록</button>
    </header>
    ${shot && here?.page ? html`<${FlowPreview}
      key=${JSON.stringify([p.visit, p.page, here.page, frame])} shelf=${board.shelf}
      source=${{ design: design.design, draft: p.page, sha: here.page }} shot=${shot} cursor=${p.cursor}
      motion=${p.motion} replay=${p.restoring} hint=${recording ? undefined : p.next}
      ready=${p.ready} failed=${p.fail} select=${p.select} disabled=${locked || !!p.link || !p.loaded}
    />` : html`<div className="db-alone" role="alert">시안 ${p.page}에서 ${frame} 화면을 열 수 없습니다.</div>`}
    <aside className="db-flow-desk">
      <${Transport} player=${p} hasSteps=${!!first} busy=${busy} />
      <p role="status"><span className="db-flow-narrow">시안 ${p.page} · ${frame} · </span>
        ${recording ? '기록 중' : playing ? '재생 중' : p.ended ? '끝' : '멈춤'} · ${p.cursor} / ${steps.length}
        ${!dirty && lib.message ? ` · ${lib.message}` : ''}</p>
      ${[p.error, lib.problem, lib.indexError].map((say, i) => say && html`<p key=${i} role="alert">${say}</p>`)}
      ${p.link ? html`<${NextDraft} player=${p} drafts=${pages.map(d => d.n)} busy=${busy} />` : html`
        <div className="db-flow-row">
          ${recording ? html`<button type="button" className="db-key db-soft" disabled=${locked}
            onClick=${p.pause}>기록 마치기</button>` : p.ended && html`
            <button type="button" className="db-key db-soft" disabled=${locked} onClick=${p.record}>이어서 기록</button>`}
          ${recording && first && html`<button type="button" className="db-key db-soft" disabled=${locked}
            onClick=${() => { setSteps(steps.slice(0, -1)); changed(true); p.back(p.cursor - 1) }}>마지막 동작 취소</button>`}
        </div>
        ${recording && html`<p>펼침이나 선택 항목을 누르세요. 단추와 링크에는 다음 시안을 연결할 수 있습니다.</p>`}
      `}
      ${current && !playing && !p.pending && html`<label className="db-flow-note">
        ${p.cursor}단계 · ${current.label}
        <textarea aria-label="단계 의견" disabled=${busy} rows="2" value=${current.comment ?? ''} placeholder="이 순간에 바꾸고 싶은 점"
          onInput=${(event: ChangeEvent<HTMLTextAreaElement>) => updateNote(event.currentTarget.value)} />
      </label>`}
      <ol aria-label="동작 순서">
        ${steps.map((step, i) => html`<li key=${i}>
          <button type="button" disabled=${locked || !p.loaded} aria-current=${i + 1 === p.cursor ? 'step' : undefined}
            onClick=${() => p.seek(i + 1)}>${i + 1}. ${step.label} · ${outcome(step)}
            ${step.comment && (playing || p.pending || i + 1 !== p.cursor) && html`<small>${step.comment}</small>`}</button>
        </li>`)}
      </ol>
      <div className="db-flow-row">
        <input type="text" aria-label="동작 이름" value=${name} disabled=${busy} placeholder="동작 이름"
          onInput=${(event: ChangeEvent<HTMLInputElement>) => { setName(event.currentTarget.value); changed(true) }} />
        <button type="button" className="db-key" disabled=${locked || !data || !dirty || !!p.link} onClick=${save}>
          ${revision ? `${revision}판 수정 저장` : '저장'}</button>
      </div>
      <p>${config.saveNotice}</p>
      <div className="db-flow-row">
        <input ref=${file} type="file" hidden accept=".json,application/json" aria-label="동작 JSON 파일"
          onChange=${(e: ChangeEvent<HTMLInputElement>) => { open(e.currentTarget.files?.[0]); e.currentTarget.value = '' }} />
        <button type="button" className="db-key db-soft" disabled=${busy} onClick=${() => file.current?.click()}>JSON 가져오기</button>
        <button type="button" className="db-key db-soft" disabled=${locked || !data}
          onClick=${() => { if (data) downloadFlow(data) }}>JSON 내보내기</button>
      </div>
    </aside>
  </section>`
}

export function DesignFlow(config: Props) {
  const library = useFlowLibrary(config.board.line, config.design, config.draft)
  return html`<${Room} key=${library.selection.key} config=${config} library=${library} />`
}
