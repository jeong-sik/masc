/** The patch's model calls, collections and comparisons. Cables address each step by its utility ID. */
import { useId, useState, type SyntheticEvent } from 'react'
import { ConfirmButton } from '../../components/primitives/confirm-button'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { validatePatchSlug } from '../../lib/patchbay-slug'
import { Instructions, OrderField, orderLabel } from './patchbay-judges'
import {
  collectionInputs,
  isModelUtility,
  isPanelSeat,
  missingPanelBoundaries,
  panelStepProblem,
  utilityKindLabel,
  utilityRemoval,
  type CollectUtility,
  type ModelUtility,
  type PanelStep,
  type PanelStepKind,
  type PatchbayCable,
  type PatchbayModelSeat,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'

interface Props {
  readonly utilities: readonly PatchbayUtility[]
  readonly cables: readonly PatchbayCable[]
  readonly editable: boolean
  readonly onChange: (step: PanelStep) => void
  readonly onCreate: (preset: string) => void
  readonly onAdd: (preset: string, kind: PanelStepKind, id: string) => void
  readonly onRemove: (id: string) => void
  readonly onRemovePanel: (preset: string) => void
}

function AddModule({ preset, taken, onCreate, onAdd }: Pick<Props, 'onCreate' | 'onAdd'> & {
  readonly preset?: string
  readonly taken: readonly string[]
}) {
  const [id, setId] = useState('')
  const problem = id === '' ? null : !validatePatchSlug(id)
    ? 'ID는 영문 소문자와 숫자로 64자까지 씁니다. 하이픈은 글자 사이에 하나씩만 넣습니다.'
    : taken.includes(id) ? '이미 사용 중인 ID입니다.' : null
  const disabled = !id || problem !== null
  return html`
    <div className="pb-approval-actions">
      <label>${preset === undefined ? '흐름 ID' : '모듈 ID'}
        <input type="text" className="pb-judge-id" value=${id} aria-invalid=${problem !== null}
          onInput=${(event: SyntheticEvent<HTMLInputElement>) => setId(event.currentTarget.value)} />
      </label>
      ${preset === undefined ? html`
        <button type="button" data-testid="pb-add-flow" disabled=${disabled} onKeyDown=${preventRepeatedEnter}
          onClick=${() => { onCreate(id); setId('') }}>입력과 출력 만들기</button>
      ` : (['MODEL', 'COLLECT', 'COMPARE'] as const).map((kind) => html`
        <button type="button" key=${kind} data-testid=${`pb-add-${kind.toLowerCase()}-${preset}`}
          disabled=${disabled} onKeyDown=${preventRepeatedEnter}
          onClick=${() => { onAdd(preset, kind, id); setId('') }}>${utilityKindLabel(kind)} 추가</button>
      `)}
      ${problem && html`<span role="status">${problem}</span>`}
    </div>
  `
}

function Collection({ step, utilities, cables, editable, onChange }: Props & { readonly step: CollectUtility }) {
  const note = useId()
  const { answers, original } = collectionInputs(step, utilities, cables)
  const problem = panelStepProblem(step)
  const short = step.minAnswered > answers.length
  return html`
    <div className="pb-approval-options">
      ${editable ? html`
        <label>최소 응답 수
          <input className="pb-judge-id" type="number" min="1" step="1" required
            value=${Number.isNaN(step.minAnswered) ? '' : step.minAnswered}
            aria-invalid=${problem !== null || short} aria-describedby=${note}
            onInput=${(event: SyntheticEvent<HTMLInputElement>) =>
              onChange({ ...step, minAnswered: event.currentTarget.valueAsNumber })} />
        </label>
      ` : html`<span>응답 ${step.minAnswered}개 이상</span>`}
      <span id=${note} role="status">
        연결된 응답 ${answers.length}개${answers.length > 0 && ` (${answers.join(', ')})`}
        · ${original ? '원문 포함 (응답 수에서 제외)' : '원문 미포함'}
        ${problem?.reason ?? (short ? '모델 호출이나 비교의 출력을 더 연결하세요.' : '')}
      </span>
    </div>
  `
}

function CompleteFlow({ preset, utilities, onCreate }: Pick<Props, 'utilities' | 'onCreate'> & { readonly preset: string }) {
  const missing = missingPanelBoundaries(preset, utilities)
  if (missing.length === 0) return null
  return html`
    <button type="button" data-testid=${`pb-complete-flow-${preset}`} onKeyDown=${preventRepeatedEnter}
      onClick=${() => onCreate(preset)}>${missing.map(utilityKindLabel).join(' · ')} 추가</button>
  `
}

function seatControls(seat: ModelUtility, props: Props) {
  const { order, instructions, webTools, maxOutputTokens, timeoutS } = seat.modelSeat
  const problem = panelStepProblem(seat)
  const change = (fields: Partial<PatchbayModelSeat>) =>
    props.onChange({ ...seat, modelSeat: { ...seat.modelSeat, ...fields } })
  const number = (field: 'maxOutputTokens' | 'timeoutS') => (event: SyntheticEvent<HTMLInputElement>) => {
    const input = event.currentTarget
    if (!input.validity.badInput) change({ [field]: input.value === '' ? null : input.valueAsNumber })
  }
  return html`
    <div className="pb-approval-options">
      <${OrderField} order=${order} onChange=${(next: string | null) => change({ order: next })} />
      <label><input type="checkbox" checked=${webTools}
        onChange=${(event: SyntheticEvent<HTMLInputElement>) => change({ webTools: event.currentTarget.checked })} />
        웹 검색과 읽기</label>
    </div>
    <${Instructions} value=${instructions}
      placeholder=${seat.kind === 'MODEL' ? '입력을 받아 수행할 일을 적으세요.' : '수집된 응답을 비교할 기준을 적으세요.'}
      onChange=${(next: string) => change({ instructions: next })} />
    <div className="pb-judge-new">
      <label>최대 출력 토큰 수
        <input type="number" className="pb-judge-id" min="1" step="1" value=${maxOutputTokens ?? ''}
          aria-invalid=${problem?.field === 'maxOutputTokens'}
          placeholder="기본값" onInput=${number('maxOutputTokens')} />
      </label>
      <label>답을 기다리는 시간(초)
        <input type="number" className="pb-judge-id" min="0" step="any" value=${timeoutS ?? ''}
          aria-invalid=${problem?.field === 'timeoutS'}
          placeholder="기본값" onInput=${number('timeoutS')} />
      </label>
    </div>
    ${problem !== null && problem.field !== 'instructions' && html`<p role="status">${problem.reason}</p>`}
  `
}

function seatSummary(seat: ModelUtility) {
  const { order, instructions, webTools, maxOutputTokens, timeoutS } = seat.modelSeat
  return html`
    <div className="pb-judge-new">
      <span>${order === null ? '기본 모델 순서' : `모델 순서 ${orderLabel(order)}`}</span>
      ${webTools && html`<span>웹 검색과 읽기</span>`}
      ${maxOutputTokens !== null && html`<span>최대 ${maxOutputTokens}토큰</span>`}
      ${timeoutS !== null && html`<span>최대 ${timeoutS}초</span>`}
    </div>
    <p className="pb-judge-text">${instructions}</p>
  `
}

function stepRemovalControl(step: PatchbayUtility, props: Props) {
  if (!props.editable) return null
  switch (utilityRemoval(step, props.utilities)) {
    case 'boundary': return null
    case 'last-step':
      return html`<span>마지막 모듈입니다. 삭제하려면 ‘흐름 전체 삭제’를 선택하세요.</span>`
    case 'module':
      return html`<button type="button" onKeyDown=${preventRepeatedEnter}
        onClick=${() => props.onRemove(step.id)}>모듈과 연결 삭제</button>`
  }
}

export function ModelSeats(props: Props) {
  const seats = props.utilities.filter(isPanelSeat)
  const presets = [...new Set(seats.map((u) => u.panelPreset))]
  if (!props.editable && presets.length === 0) return null
  return html`
    <div className="pb-approval" data-testid="pb-model-seats">
      <details>
        <summary>모델 흐름 · ${presets.length}개${presets.length === 0 && ' · 새로 만들기'}</summary>
        <div className="pb-approval-body">
          ${props.editable && html`
            <span>입력과 출력을 만들고 모듈을 추가한 뒤 선반에서 케이블로 연결하세요.
              모델 호출은 입력 하나를 받습니다. 여러 응답은 수집으로 모으세요. 원문을 포함하려면 원문 입력도 수집에 연결하세요.
              응답 비교는 수집 결과 하나를 받아 구조화된 비교 결과를 만듭니다. 마지막 모듈 하나를 출력에 연결하세요.</span>
            <${AddModule} taken=${presets} onCreate=${props.onCreate} onAdd=${props.onAdd} />
          `}
          ${seats.some(isModelUtility) && html`
            <span>Claude Code와 Codex 같은 공식 클라이언트에는 웹 검색과 최대 출력 토큰 설정이 적용되지 않습니다.</span>
          `}
          ${presets.map((preset) => html`
            <section key=${preset} className="pb-model-flow" aria-label=${preset} data-testid=${`pb-model-flow-${preset}`}>
              <div className="pb-approval-head">
                <strong>${preset}</strong>
                ${props.editable && html`
                  <${CompleteFlow} preset=${preset} utilities=${props.utilities} onCreate=${props.onCreate} />
                  <${ConfirmButton} className="pb-btn pb-btn--sm pb-btn--danger"
                    label=${`${preset} 흐름 전체 삭제`}
                    question=${`초안에서 ${preset} 흐름의 모든 모듈과 안팎의 연결을 삭제할까요?`}
                    onConfirm=${() => props.onRemovePanel(preset)}>흐름 전체 삭제<//>
                `}
              </div>
              ${props.editable && html`
                <${AddModule} preset=${preset} taken=${props.utilities.map((u) => u.id)}
                  onCreate=${props.onCreate} onAdd=${props.onAdd} />
              `}
              ${seats.filter((u) => u.panelPreset === preset).map((step) => html`
                <div className="pb-approval-row" key=${step.id} data-testid=${`pb-model-seat-${step.id}`}>
                  <div className="pb-approval-head">
                    <strong>${utilityKindLabel(step.kind)} · ${step.id}</strong>
                    ${stepRemovalControl(step, props)}
                  </div>
                  ${step.kind === 'COLLECT' ? html`<${Collection} step=${step} ...${props} />`
                    : isModelUtility(step) && (props.editable ? seatControls(step, props) : seatSummary(step))}
                </div>
              `)}
            </section>
          `)}
        </div>
      </details>
    </div>
  `
}
