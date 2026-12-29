/** The models on the patch's own panel and judge cards. Their wires keep the same seat IDs when an order changes. */
import { useId, type SyntheticEvent } from 'react'
import { ConfirmButton } from '../../components/primitives/confirm-button'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { Instructions, OrderField, orderLabel } from './patchbay-judges'
import {
  modelSeatProblem,
  panelAnswerCapacity,
  utilityKindLabel,
  type ModelUtility,
  type PanelMemberKind,
  type PatchbayCable,
  type PatchbayModelSeat,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'

interface Props {
  readonly utilities: readonly PatchbayUtility[]
  readonly cables: readonly PatchbayCable[]
  readonly editable: boolean
  readonly onChange: (seat: ModelUtility) => void
  readonly onAdd: (panel: string, kind: PanelMemberKind) => void
  readonly onRemove: (id: string) => void
  readonly onRemovePanel: (panel: string) => void
}

function Quorum({ final, utilities, cables, editable, onChange }: Props & {
  readonly final: Extract<ModelUtility, { kind: 'FUSION_FINAL' }>
}) {
  const note = useId()
  const { total, connected } = panelAnswerCapacity(final.fusionPreset, utilities, cables)
  const minimum = final.modelSeat.minAnswered
  const short = minimum > connected
  return html`
    <span>
      ${editable ? html`
        <label>심의에 필요한 답
          <select className="pb-dsl-select" value=${minimum} aria-invalid=${short}
            aria-describedby=${short ? note : undefined}
            onChange=${(event: SyntheticEvent<HTMLSelectElement>) =>
              onChange({ ...final, modelSeat: { ...final.modelSeat, minAnswered: Number(event.currentTarget.value) } })}>
            ${Array.from({ length: total }, (_, index) => html`
              <option key=${index} value=${index + 1}>${index + 1}개 이상${index >= connected ? ' (연결 부족)' : ''}</option>
            `)}
            ${minimum > total && html`<option value=${minimum}>${minimum}개 이상 (패널 부족)</option>`}
          </select>
        </label>
      ` : html`<span>답 ${minimum}개 이상</span>`}
      ${short && html`
        <span role="status" id=${note}>
          입력에서 출력까지 연결된 패널은 ${connected}개입니다. 답을 ${minimum}개 받으려면 패널을 더 연결하세요.
        </span>
      `}
    </span>
  `
}

function seatControls(seat: ModelUtility, props: Props) {
  const { order, instructions, webTools, maxOutputTokens, timeoutS } = seat.modelSeat
  const problem = modelSeatProblem(seat, props.utilities)
  const change = (fields: Partial<PatchbayModelSeat>) => {
    const model = { ...seat.modelSeat, ...fields }
    props.onChange(seat.kind === 'FUSION_FINAL'
      ? { ...seat, modelSeat: { ...model, minAnswered: seat.modelSeat.minAnswered } }
      : { ...seat, modelSeat: model })
  }
  const number = (field: 'maxOutputTokens' | 'timeoutS') => (event: SyntheticEvent<HTMLInputElement>) => {
    const input = event.currentTarget
    if (!input.validity.badInput) change({ [field]: input.value === '' ? null : input.valueAsNumber })
  }
  return html`
    <div className="pb-approval-options">
      ${'fusionMember' in seat && html`
        <label>자리 이름
          <input type="text" className="pb-judge-id" value=${seat.fusionMember} required
            aria-invalid=${problem?.field === 'fusionMember'}
            onInput=${(event: SyntheticEvent<HTMLInputElement>) =>
              props.onChange({ ...seat, fusionMember: event.currentTarget.value })} />
        </label>
      `}
      <${OrderField} order=${order} onChange=${(next: string | null) => change({ order: next })} />
      ${seat.kind === 'FUSION_FINAL' && html`<${Quorum} final=${seat} ...${props} />`}
      <label><input type="checkbox" checked=${webTools}
        onChange=${(event: SyntheticEvent<HTMLInputElement>) => change({ webTools: event.currentTarget.checked })} />
        웹 검색과 읽기</label>
    </div>
    <${Instructions} value=${instructions}
      placeholder=${seat.kind === 'FUSION_PANEL' ? '어떤 관점으로 답할지 적으세요.' : '어떤 기준으로 답을 모을지 적으세요.'}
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

function seatSummary(seat: ModelUtility, props: Props) {
  const { order, instructions, webTools, maxOutputTokens, timeoutS } = seat.modelSeat
  return html`
    <div className="pb-judge-new">
      <span>${order === null ? '기본 모델 순서' : `모델 순서 ${orderLabel(order)}`}</span>
      ${seat.kind === 'FUSION_FINAL' && html`<${Quorum} final=${seat} ...${props} />`}
      ${webTools && html`<span>웹 검색과 읽기</span>`}
      ${maxOutputTokens !== null && html`<span>최대 ${maxOutputTokens}토큰</span>`}
      ${timeoutS !== null && html`<span>최대 ${timeoutS}초</span>`}
    </div>
    <p className="pb-judge-text">${instructions}</p>
  `
}

export function ModelSeats(props: Props) {
  const seats = props.utilities.filter((u): u is ModelUtility => 'modelSeat' in u)
  if (seats.length === 0) return null
  return html`
    <div className="pb-approval" data-testid="pb-model-seats">
      <details>
        <summary>패널과 심판 · ${seats.length}자리</summary>
        <div className="pb-approval-body">
          <span>Claude Code와 Codex 같은 공식 클라이언트에는 웹 검색과 최대 출력 토큰 설정이 적용되지 않습니다.</span>
          ${seats.map((seat) => html`
            <div className="pb-approval-row" key=${seat.id} data-testid=${`pb-model-seat-${seat.id}`}>
              <div className="pb-approval-head">
                <strong>${seat.fusionPreset} · ${utilityKindLabel(seat.kind)} ${'fusionMember' in seat && seat.fusionMember}</strong>
                <span className="mono">${seat.id}</span>
                ${props.editable && 'fusionMember' in seat && html`
                  <button type="button" onKeyDown=${preventRepeatedEnter} onClick=${() => props.onRemove(seat.id)}>자리와 연결 삭제</button>
                `}
              </div>
              ${props.editable ? seatControls(seat, props) : seatSummary(seat, props)}
            </div>
          `)}
          ${props.editable && seats.filter((seat) => seat.kind === 'FUSION_FINAL').map(({ fusionPreset }) => html`
            <div key=${fusionPreset} className="pb-approval-actions">
              <strong>${fusionPreset}</strong>
              <button type="button" data-testid=${`pb-add-panel-${fusionPreset}`}
                onClick=${() => props.onAdd(fusionPreset, 'FUSION_PANEL')}>패널 추가</button>
              <button type="button" data-testid=${`pb-add-judge-${fusionPreset}`}
                onClick=${() => props.onAdd(fusionPreset, 'FUSION_JUDGE')}>1차 심판 추가</button>
              <span>새 자리에 지시문을 적고 선반에서 연결하세요.</span>
              <${ConfirmButton} className="pb-btn pb-btn--sm pb-btn--danger"
                label=${`${fusionPreset} 패널 전체 삭제`}
                question=${`초안에서 ${fusionPreset} 패널의 모든 자리와 패널 안팎의 연결을 삭제할까요?`}
                onConfirm=${() => props.onRemovePanel(fusionPreset)}>패널 전체 삭제<//>
            </div>
          `)}
        </div>
      </details>
    </div>
  `
}
