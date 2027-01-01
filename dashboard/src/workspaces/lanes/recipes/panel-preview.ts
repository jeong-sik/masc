import { html } from '../../../lib/html'
import { panelPorts } from '../../../lib/patchbay-address'
import { isModelUtility, quoteTomlString, shortPortLabel, utilityKindLabel } from '../../../patchbay/patchbay-model'
import type { Panel, PanelChoice } from './panels'
import type { Ports } from './ports'
import type { Route } from './wiring'

export function PanelPreview({ panel, choice, row, ports }: {
  readonly panel: Panel
  readonly choice: PanelChoice
  readonly row: Route
  readonly ports: Ports
}) {
  const models = panel.utilities.filter(isModelUtility)
  const connected = models.filter(model => panel.onPath.has(model.id)).length
  const source = ports.from.get(row.signal)?.find(item => item.value === row.source)
  const recipient = (value: string) => ports.targets.get(value)?.label ?? (value ? '다시 선택' : '받는 곳 선택')
  const failure = choice.failureTarget
  return html`
    <section className="pb-recipe-panel-preview" aria-label="선택한 패널 배선" aria-live="polite"
      data-template=${panel.templateId} data-preset=${panel.preset}
      data-connected=${connected} data-total=${models.length}>
      <strong>패널 · ${panel.preset}</strong>
      <small>예제 · ${panel.example}</small>
      ${panel.result
        ? html`<span data-output=${panel.result.id} data-kind=${panel.result.kind}>출력 · ${panel.result.label} (${panel.result.id})</span>`
        : html`<strong role="alert">원문에서 이어지는 모듈 하나를 결과 출력에 연결하세요.</strong>`}
      <span>모델 호출과 비교 ${models.length}개 중 ${connected}개가 원문에서 출력까지 이어집니다.</span>
      ${panel.collections.map(({ id, answers, minimum, original }) => html`
        <div key=${id} data-collector=${id} data-connected=${answers.length} data-minimum=${minimum}>
          <b>수집 · ${id}</b>　직접 연결한 응답 ${answers.length}개 · 최소 ${minimum}개
          <div>${answers.length ? answers.join(', ') : '연결된 응답 없음'}${original && ' · 원문 별도 포함'}</div>
          ${answers.length < minimum && html`<strong role="alert">이 수집에 필요한 응답이 부족합니다. 배선이나 최소 응답 수를 조정하세요.</strong>`}
        </div>
      `)}
      <dl>
        <dt>${shortPortLabel(panelPorts.input)}</dt>
        <dd>${source?.label ?? (row.source ? '출력 다시 선택' : '출력 선택')}</dd>
        <dt>${shortPortLabel(panelPorts.settled)}</dt><dd>${recipient(row.target)}</dd>
        <dt>${shortPortLabel(panelPorts.degraded)}</dt><dd>${recipient(failure ?? row.target)}
          ${failure && ports.targets.get(failure)?.group && ' · 한 명에게 전달'}</dd>
      </dl>
      <details>
        <summary>호출별 연결과 모델 순서 · ${models.length}개</summary>
        <ul>
          ${models.map(seat => html`
            <li key=${seat.id} data-seat=${seat.id} data-connected=${panel.onPath.has(seat.id)}>
              <b>${utilityKindLabel(seat.kind)} ${seat.id}</b>
              ${!panel.onPath.has(seat.id) && html`<strong> · 연결 끊김</strong>`}
              <div>${seat.modelSeat.order === null ? '작업공간 기본 순서' : `모델 순서 ${quoteTomlString(seat.modelSeat.order)}`}</div>
            </li>
          `)}
        </ul>
      </details>
      <small>선택한 패널의 모듈과 내부 배선만 가져옵니다. 꺼진 초안에서 모델과 지시문을 바꿀 수 있습니다. 켜기 전에 서버가 순환과 입력 조건을 확인합니다.</small>
    </section>
  `
}
