import { html } from '../../../lib/html'
import { panelPorts } from '../../../lib/patchbay-address'
import { quoteTomlString, shortPortLabel, utilityKindLabel, type ModelUtility } from '../../../patchbay/patchbay-model'
import type { Panel, PanelChoice } from './panels'
import type { Ports } from './ports'
import type { Route } from './wiring'

export function PanelPreview({ panel, choice, row, ports }: {
  readonly panel: Panel
  readonly choice: PanelChoice
  readonly row: Route
  readonly ports: Ports
}) {
  const { capacity: { connected, total }, minimum } = panel
  const models = panel.utilities.filter((seat): seat is ModelUtility => 'modelSeat' in seat)
  const source = ports.from.get(row.signal)?.find(item => item.value === row.source)
  const recipient = (value: string) => ports.targets.get(value)?.label ?? (value ? '다시 선택' : '받는 곳 선택')
  const failure = choice.failureTarget
  return html`
    <section className="pb-recipe-panel-preview" aria-label="선택한 패널 배선" aria-live="polite"
      data-template=${panel.templateId} data-preset=${panel.preset}
      data-connected=${connected} data-total=${total} data-minimum=${minimum}>
      <strong>${panel.label} · ${panel.preset}</strong>
      ${panel.label !== panel.templateId && html`<small>예제 ID · ${panel.templateId}</small>`}
      <span>응답 자리 ${total}개 중 ${connected}개 연결 · 종합에 필요한 답 ${minimum}개</span>
      ${connected < minimum
        ? html`<strong role="alert">연결된 응답 자리가 부족합니다. 꺼진 초안에서 배선이나 최소 응답 수를 조정하세요.</strong>`
        : html`<small>여기서는 연결된 자리만 셉니다. 패치를 켜기 전에 서버가 순환 배선이 없는지, 출력에 심판 한 자리만 연결됐는지도 확인합니다.</small>`}
      <dl>
        <dt>${shortPortLabel(panelPorts.input)}</dt>
        <dd>${source?.label ?? (row.source ? '출력 다시 선택' : '출력 선택')}</dd>
        <dt>${shortPortLabel(panelPorts.settled)}</dt><dd>${recipient(row.target)}</dd>
        <dt>${shortPortLabel(panelPorts.degraded)}</dt><dd>${recipient(failure ?? row.target)}
          ${failure && ports.targets.get(failure)?.group && ' · 한 명에게 전달'}</dd>
      </dl>
      <details>
        <summary>자리별 연결과 모델 순서 · ${models.length}자리</summary>
        <ul>
          ${models.map(seat => html`
            <li key=${seat.id} data-seat=${seat.id} data-connected=${panel.onPath.has(seat.id)}>
              <b>${utilityKindLabel(seat.kind)} ${'panelMember' in seat && seat.panelMember}</b>
              ${!panel.onPath.has(seat.id) && html`<strong> · 연결 끊김</strong>`}
              <div>${seat.modelSeat.order === null ? '작업공간 기본 순서' : `모델 순서 ${quoteTomlString(seat.modelSeat.order)}`}</div>
            </li>
          `)}
        </ul>
      </details>
      <small>선택한 패널의 자리와 내부 배선만 가져옵니다. 운영자용 초안에서 모델과 지시문을 바꿀 수 있습니다.</small>
    </section>
  `
}
