import { signal } from '@preact/signals-react'
import { useEffect, useRef, useState, type ChangeEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { holdUnsaved } from '../../core/unsaved'
import {
  WORKFLOW_ITEMS, applyWorkflow, draftWorkflow, draftWorkflowOutput, exportWorkflow, previewWorkflow, workflowOutputOptions,
  type OutputDraft, type OutputOptions,
  type DraftWake, type Outcome, type WorkflowRow, type WorkflowItem, type WorkflowSchedule,
} from '../../api/settings-transfer'
import { SETTINGS_ITEM_LABEL, WORKFLOW_MODEL_LABEL } from './settings-item-label'
import { canBeSaved, settingKey, wentWell, WorkflowRows } from './settings-import-panel'
import { toggled } from './toggled'
import { WorkflowOutputDraft } from './workflow-output-draft'
import { WorkflowScheduleDraft } from './workflow-schedule-draft'
import './workflow-panel.css'

interface Document {
  readonly text: string
  readonly original: string
  readonly name: string
  readonly notes: readonly string[]
}

const blank: Document = { text: '', original: '', name: '', notes: [] }
// No browser storage. Like the raw runtime editor, keep an edit across navigation within this session.
const draft = signal<Document>(blank)
holdUnsaved({
  isHeld: () => draft.peek().text !== draft.peek().original,
  forget: () => { draft.value = blank },
})

type Composer =
  | { kind: 'schedules'; rows: readonly WorkflowSchedule[] }
  | { kind: 'output'; options: OutputOptions }

type Step =
  | { kind: 'edit' }
  | { kind: 'read' | 'draft' }
  | { kind: 'replace'; next: Document }
  | { kind: 'compare' }
  | { kind: 'error'; message: string }
  | { kind: 'review'; rows: readonly WorkflowRow[] }
  | { kind: 'saving'; rows: readonly WorkflowRow[] }
  | { kind: 'result'; rows: readonly WorkflowRow[]; outcomes: ReadonlyMap<string, Outcome> }

function download(text: string) {
  const url = URL.createObjectURL(new Blob([text], { type: 'application/toml;charset=utf-8' }))
  const link = document.createElement('a')
  link.download = 'workflow.toml'
  link.href = url
  link.click()
  URL.revokeObjectURL(url)
}

function itemLabel(item: WorkflowItem) {
  if (item === 'schedules') return '반복 예약의 전달 방식과 실행 주기'
  if (item === 'runtime') return WORKFLOW_MODEL_LABEL
  return SETTINGS_ITEM_LABEL[item]
}

export function WorkflowPanel() {
  const [items, setItems] = useState<ReadonlySet<WorkflowItem>>(new Set<WorkflowItem>(['patches', 'schedules']))
  const [step, setStep] = useState<Step>({ kind: 'edit' })
  const [composer, setComposer] = useState<Composer | null>(null)
  const [selected, setSelected] = useState<ReadonlySet<string>>(new Set())
  const request = useRef<AbortController | null>(null)
  const file = useRef<HTMLInputElement>(null)
  const editor = useRef<HTMLTextAreaElement>(null)
  const replacement = useRef<HTMLDivElement>(null)
  const composing = useRef<HTMLDivElement>(null)
  const scheduleButton = useRef<HTMLButtonElement>(null)
  const outputButton = useRef<HTMLButtonElement>(null)
  const review = useRef<HTMLDivElement>(null)
  const source = draft.value
  const changed = source.text !== source.original
  const busy = step.kind === 'read' || step.kind === 'draft' || step.kind === 'saving' || step.kind === 'compare'
  const locked = busy || step.kind === 'replace'
  const drafting = !!composer && step.kind !== 'replace'
  const rows = 'rows' in step ? step.rows : []
  const available = rows.filter(canBeSaved)
  const chosen = available.filter(row => selected.has(settingKey(row)))
  const enabled = chosen.filter(row => row.patch?.enabled).length
  const operator = chosen.filter(row => row.patch?.operatorAuthority).length
  const outcomes = step.kind === 'result' ? step.outcomes : new Map<string, Outcome>()
  const saved = [...outcomes.values()].filter(wentWell).length

  useEffect(() => () => request.current?.abort(), [])
  useEffect(() => {
    if (!drafting) return
    composing.current?.focus({ preventScroll: true })
    composing.current?.scrollIntoView?.({ block: 'start' })
  }, [drafting])
  useEffect(() => {
    if (drafting) {
      if (step.kind === 'error') composing.current?.querySelector('[role="alert"]')?.scrollIntoView?.({ block: 'center' })
    } else if (step.kind === 'replace') {
      replacement.current?.focus()
    } else if (step.kind === 'review' || step.kind === 'error' || step.kind === 'result') {
      review.current?.focus({ preventScroll: true })
      review.current?.scrollIntoView?.({ block: 'nearest' })
    }
  }, [drafting, step.kind])

  function start(kind: 'read' | 'draft' | 'compare' | 'saving') {
    request.current?.abort()
    const controller = new AbortController()
    request.current = controller
    setStep(kind === 'saving' ? { kind, rows } : { kind })
    return controller.signal
  }

  function edit(next: Document) {
    draft.value = next
    setSelected(new Set())
    setStep({ kind: 'edit' })
  }

  function openDocument(next: Document) {
    setComposer(null)
    edit(next)
    requestAnimationFrame(() => {
      editor.current?.focus({ preventScroll: true })
      editor.current?.scrollIntoView?.({ block: 'nearest' })
    })
  }

  function replace(next: Document) {
    if (changed && next.text !== source.text) setStep({ kind: 'replace', next })
    else openDocument(next)
  }

  async function load() {
    const signal = start('read')
    const result = await exportWorkflow(WORKFLOW_ITEMS.filter(item => items.has(item)), signal)
    if (signal.aborted) return
    if (!result.ok) return setStep({ kind: 'error', message: result.error.message })
    const { toml, warnings, omitted } = result.value
    replace({
      name: '현재 서버에서 불러온 설정', original: toml, text: toml,
      notes: omitted ? [...warnings, `개인 소유 항목 ${omitted}개는 제외했습니다.`] : warnings,
    })
  }

  function closeComposer() {
    const opener = composer?.kind === 'output' ? outputButton : scheduleButton
    setComposer(null)
    setStep({ kind: 'edit' })
    requestAnimationFrame(() => opener.current?.focus())
  }

  async function compose() {
    const signal = start('read')
    const result = await exportWorkflow(['schedules'], signal)
    if (signal.aborted) return
    if (!result.ok) return setStep({ kind: 'error', message: result.error.message })
    setComposer({ kind: 'schedules', rows: result.value.schedules })
    setStep({ kind: 'edit' })
  }

  async function create(patch: string, wake: DraftWake, targets: readonly WorkflowSchedule[]) {
    const signal = start('draft')
    const result = await draftWorkflow(patch, wake, targets, signal)
    if (signal.aborted) return
    if (!result.ok) return setStep({ kind: 'error', message: result.error.message })
    replace({ text: result.value, original: '', notes: [], name: `새 패치 ${patch} · 반복 예약 ${targets.length}개` })
  }

  async function composeOutput() {
    const signal = start('read')
    const result = await workflowOutputOptions(signal)
    if (signal.aborted) return
    if (!result.ok) return setStep({ kind: 'error', message: result.error.message })
    setComposer({ kind: 'output', options: result.value })
    setStep({ kind: 'edit' })
  }

  async function createOutput(input: OutputDraft) {
    const signal = start('draft')
    const result = await draftWorkflowOutput(input, signal)
    if (signal.aborted) return
    if (!result.ok) return setStep({ kind: 'error', message: result.error.message })
    replace({
      text: result.value, original: '', name: `새 패치 ${input.patch} · ${input.target.installation_id} / ${input.target.output} → ${input.keeper}`,
      notes: ['운영자 권한을 쓰는 새 패치입니다. 변경 비교에서 패치와 출력별 모델 배정을 함께 선택하세요.'],
    })
  }

  async function pick(event: ChangeEvent<HTMLInputElement>) {
    const picked = event.currentTarget.files?.[0]
    event.currentTarget.value = ''
    if (!picked) return
    const signal = start('read')
    try {
      const text = new TextDecoder('utf-8', { fatal: true }).decode(await picked.arrayBuffer())
      if (!signal.aborted) replace({ name: picked.name, original: text, text, notes: [] })
    } catch {
      if (!signal.aborted) setStep({ kind: 'error', message: '파일을 읽지 못했습니다. UTF-8 TOML 파일을 선택하세요.' })
    }
  }

  async function compare() {
    const signal = start('compare')
    const result = await previewWorkflow(source.text, signal)
    if (signal.aborted) return
    if (!result.ok) return setStep({ kind: 'error', message: result.error.message })
    setSelected(new Set())
    setStep({ kind: 'review', rows: result.value })
  }

  async function save() {
    if (step.kind !== 'review' || !chosen.length) return
    const signal = start('saving')
    const result = await applyWorkflow(source.text, chosen, signal)
    if (signal.aborted) return
    if (!result.ok) {
      setStep({ kind: 'error', message: `저장 결과를 확인할 수 없습니다. 일부가 이미 반영됐을 수 있으니 다시 비교하세요. ${result.error.message}` })
      return
    }
    const outcomes = new Map(result.value.map(row => [settingKey(row), row.outcome]))
    if (chosen.length === available.length && !rows.some(row => row.standing.kind === 'refused')
        && result.value.every(row => wentWell(row.outcome))) {
      draft.value = { ...source, original: source.text }
    }
    setStep({ kind: 'result', rows, outcomes })
  }

  return html`
    <section className="wf-panel" data-testid="workflow-panel">
      ${!composer && html`
        <div className="wf-box">
          <h3>1　편집할 설정</h3>
          <p>서버에서 선택한 항목을 불러오거나 파일을 여세요. 아래 편집기에 바로 붙여넣어도 됩니다.</p>
          <div className="wf-options">
            ${WORKFLOW_ITEMS.map(item => html`
              <label key=${item}><input type="checkbox" value=${item} checked=${items.has(item)} disabled=${locked}
                onChange=${() => setItems(before => toggled(before, item))} /> ${itemLabel(item)}</label>`)}
          </div>
          <div className="wf-actions">
            <button type="button" className="btn-primary" onClick=${load} disabled=${locked || !items.size}
              data-testid="workflow-load">${step.kind === 'read' ? '불러오는 중…' : '현재 설정 불러오기'}</button>
            <input ref=${file} type="file" accept=".toml,application/toml,text/plain" hidden disabled=${locked}
              data-testid="workflow-file" onChange=${pick} />
            <button type="button" className="btn-ghost" disabled=${locked} onClick=${() => file.current?.click()}>파일 열기</button>
            <button type="button" ref=${scheduleButton} className="btn-ghost" disabled=${locked} onClick=${compose}
              data-testid="workflow-compose">반복 예약으로 배선 만들기</button>
            <button type="button" ref=${outputButton} className="btn-ghost" disabled=${locked} onClick=${composeOutput}
              data-testid="workflow-output">Add-on 출력을 패치로 넘기기</button>
          </div>
        </div>`}
      ${composer && html`
        <div className="wf-box" hidden=${!drafting} ref=${composing} tabIndex=${-1}>
          ${composer.kind === 'schedules' && html`
            <${WorkflowScheduleDraft} schedules=${composer.rows} locked=${locked} create=${create}
              error=${step.kind === 'error' ? step.message : null} close=${closeComposer} />`}
          ${composer.kind === 'output' && html`
            <${WorkflowOutputDraft} options=${composer.options} locked=${locked} create=${createOutput}
              error=${step.kind === 'error' ? step.message : null} close=${closeComposer} />`}
        </div>`}
      ${step.kind === 'replace' && html`
        <div className="wf-box wf-alert" role="alert" ref=${replacement} tabIndex=${-1}>
          <p>${step.next.name ? `편집 중인 내용을 지우고 ${step.next.name} 내용을 여시겠어요?` : '편집 중인 내용을 지울까요?'}</p>
          <div className="wf-actions">
            <button type="button" className="btn-ghost" onClick=${() => setStep({ kind: 'edit' })}>계속 편집</button>
            <button type="button" className="btn-primary" onClick=${() => openDocument(step.next)}>${step.next.name ? '새 내용으로 교체' : '지우기'}</button>
          </div>
        </div>
      `}
      <div className="wf-box" hidden=${drafting}>
        <div className="wf-title">
          <h3><label htmlFor="workflow-toml">2　워크플로 TOML</label></h3>
          <div className="wf-actions">
            <button type="button" className="btn-ghost" disabled=${locked || !source.text} onClick=${() => replace(blank)}>비우기</button>
            <button type="button" className="btn-ghost" disabled=${busy || !source.text}
              onClick=${() => download(source.text)}>TOML 내려받기</button>
          </div>
        </div>
        <p>파일에 없는 항목은 그대로 둡니다. 패치·그룹·Keeper·Add-on 선언은 선택한 문서 전체가 교체됩니다. 지시문이나 비공개 설정이 담길 수 있으니 공유에 주의하세요.</p>
        <details>
          <summary>반복 예약을 배선으로 옮기는 방법</summary>
          <p>위에서 ‘반복 예약으로 배선 만들기’를 누르면 새 패치가 포함된 초안을 만들 수 있습니다. 직접 편집하려면 delivery를 "patchbay"로 바꾸고 urgency를 지운 다음, 활성 패치에
            이 예약에서 같은 Keeper의 받은함으로 가는 선을 하나 연결합니다. 원래 대화에 답하는 예약은 now 또는 at_tick이 필요합니다.</p>
          <p>돌아가려면 먼저 현재 설정을 내려받아 두세요. 배선 초안은 예약 내용과 실행 시각을 유지합니다. 전환하면 대기열의 개별 긴급도는 해제되고 선의 전달 시점이 적용됩니다.</p>
        </details>
        <details>
          <summary>반복 실행 시각과 간격 바꾸기</summary>
          <p>‘현재 설정 불러오기’에서 반복 예약을 선택하세요. Keeper 예약은 [[schedules]], Add-on을 직접 실행하는 예약은 [[addon_schedules]]에서 recurrence 한 줄을 바꿉니다. 아래는 매일 오전 8시 30분 예시입니다.</p>
          <pre className="wf-route-change">recurrence = { kind = "daily", hour = 8, minute = 30, timezone = "Asia/Seoul" }</pre>
          <p>저장하면 새 시각부터 실행됩니다. interval은 저장 후 지정한 초가 지나면 처음 실행됩니다. 원래 실행할 작업과 담당자는 그대로입니다.</p>
        </details>
        <details>
          <summary>Add-on 출력에 모델을 쓰거나 패치베이로 넘기기</summary>
          <p>‘Add-on 출력별 모델 배정’을 불러오면 runtime.addon_exact_lanes 아래에서 출력마다 모델 순서와 응답 한도를 바꿀 수 있습니다. enabled = false는 해당 출력을 끕니다.</p>
          <p>새 배선이 필요하면 위에서 ‘Add-on 출력을 패치로 넘기기’를 선택하세요. 출력을 고르고 담당자, 새 패치 ID와 지시를 입력하면 전환 요청도 함께 생성합니다.</p>
          <p>이미 실행 절차로 연결돼 있다면 해당 모델 표를 [[patchbay_outputs]]로 교체하고 installation_id, output, run_id를 넣으세요. 같은 Add-on의 선언도 바꿀 경우 선언을 먼저 저장한 뒤 전환 요청을 다시 비교하세요.</p>
          <p>파일에 적은 모델 배정과 전환을 한 번에 저장합니다. 다른 모델과 공급자 계정은 그대로 둡니다.</p>
        </details>
        ${source.name && html`<p className="wf-sub">${source.name}${changed && ' · 편집 중'}</p>`}
        ${source.notes.map((note, i) => html`<p key=${i} className="wf-alert">${note}</p>`)}
        <textarea ref=${editor} id="workflow-toml" name="workflow" className="mono" data-testid="workflow-text"
          aria-label="워크플로 TOML" autoCapitalize="off" autoCorrect="off" autoComplete="off" spellCheck=${false}
          placeholder="version = 1" disabled=${locked} value=${source.text}
          onInput=${(ev: SyntheticEvent<HTMLTextAreaElement>) => edit({ ...source, text: ev.currentTarget.value })} />
      </div>
      ${!composer && step.kind !== 'replace' && html`
        <div ref=${review} className="wf-box wf-review set-import-wrap" tabIndex=${-1}>
          <h3>3　변경 검토</h3>
          ${step.kind === 'error' && html`<div role="alert" className="ap-error">${step.message}</div>`}
          ${step.kind === 'compare' && html`<p role="status">서버 저장본과 비교하고 있습니다.</p>`}
          ${step.kind === 'edit' && html`<p>비교하면 항목별 차이와 저장할 수 없는 이유를 확인할 수 있습니다.</p>`}
          ${'rows' in step && html`
            ${step.kind === 'review' && available.length > 0 && html`
              <p>저장할 항목을 고르세요. 켜진 패치는 바로 동작하며, 항목마다 저장 결과가 다를 수 있습니다.</p>
              <label><input type="checkbox" checked=${chosen.length === available.length}
                onChange=${() => setSelected(new Set(chosen.length === available.length ? [] : available.map(settingKey)))}
                data-testid="workflow-all" /> 저장 가능한 항목 모두 선택</label>
            `}
            ${step.kind === 'result' && html`
              <p role="status" data-testid="workflow-result">반영 확인 ${saved}개 · 미반영 또는 확인 필요 ${outcomes.size - saved}개</p>
            `}
            <${WorkflowRows} rows=${rows} choice=${{
              chosen: selected, outcomes, locked: step.kind !== 'review',
              choose: (key: string) => setSelected(before => toggled(before, key)),
            }} />
          `}
        </div>
        <div className="wf-dock">
          <span role="status">${step.kind === 'review'
            ? `변경 ${available.length}개 중 ${chosen.length}개 선택${enabled ? ` · 저장 후 켜짐 ${enabled}개` : ''}${operator ? ` · 운영자 권한 ${operator}개` : ''}`
            : step.kind === 'result'
              ? `반영 확인 ${saved}개${outcomes.size > saved ? ` · 확인 필요 ${outcomes.size - saved}개` : ''}`
              : changed ? '편집 중' : '서버 저장 전'}</span>
          <div className="wf-actions">
            <button type="button" className=${step.kind === 'review' || step.kind === 'saving' ? 'btn-ghost' : 'btn-primary'}
              disabled=${locked || !source.text.trim()} onClick=${compare}
              data-testid="workflow-compare">${step.kind === 'compare' ? '비교 중…' : 'rows' in step ? '다시 비교' : '변경 비교'}</button>
            ${(step.kind === 'review' || step.kind === 'saving') && html`
              <button type="button" className="btn-primary" disabled=${locked || !chosen.length}
                data-testid="workflow-apply" onClick=${save}>${step.kind === 'saving' ? '저장 중…' : '선택 저장'}</button>`}
          </div>
        </div>
      `}
    </section>
  `
}
