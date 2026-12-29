import { html } from '../../lib/html'
import type { ChannelNames } from '../../patchbay/patchbay-channel-filter'
import {
  bringsOwnerMentions, humanFilterLabel, humanGateLabel, shortJackLabel, wakeModeText,
  type PatchbayCable, type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import './patchbay-run-order.css'

const stages = [
  ['input', '최초 입력'], ['condition', '통과 조건'], ['delivery', '전달'], ['start', '턴 시작'],
  ['request', '도구 요청'], ['approval', '승인 확인'], ['result', '실행 결과'], ['end', '턴 종료'],
] as const

type Stage = typeof stages[number][0]
type Step = { value: string; tone?: 'ok' | 'wait' | 'error' | 'unknown' }

export function RunOrder({ values, observed }: {
  readonly values: Record<Stage, Step>
  readonly observed: boolean
}) {
  return html`
    <ol className="pb-run-order" aria-label=${observed ? '이 사건의 실행 순서' : '설정된 실행 순서'}>
      ${stages.map(([key, title], i) => html`
        <li key=${key} data-stage=${key} data-tone=${values[key].tone}>
          <strong><span className="pb-run-index" aria-hidden="true">${i + 1}</span>${title}</strong>
          <span>${values[key].value}</span>
        </li>
      `)}
    </ol>
  `
}

export function runInput(jack: string, label: string) {
  return bringsOwnerMentions({ fromJack: jack }) ? 'Slack 주인 @멘션' : label
}

/** No policy or delivery status is inferred from this description. The
 * saved settings may have changed after any particular passage. */
export function RunGuide({ cable, enabled, names, groups, utilities, onTrace, onPolicy }: {
  readonly cable: PatchbayCable | null
  readonly enabled: boolean
  readonly names?: ChannelNames
  readonly groups: ReadonlyMap<string, string>
  readonly utilities: ReadonlyMap<string, PatchbayUtility>
  readonly onTrace: () => void
  readonly onPolicy?: () => void
}) {
  const condition = cable && [
    humanFilterLabel(cable.whenFilter, names), humanGateLabel(cable.gate, groups), cable.excludeActor && '작성자 제외',
  ].filter(Boolean).join(' · ')
  return html`
    <section className="pb-run" aria-label="Keeper 실행 순서">
      <header>
        <strong>실행 순서</strong>
        <span>${enabled ? '저장된 설정' : '꺼진 패치'} · 5~7단계는 도구마다 반복되거나 생략됩니다.</span>
        <div>
          ${onPolicy && html`<button type="button" className="pb-btn" onClick=${onPolicy}>6단계 승인 경로</button>`}
          <button type="button" className="pb-btn" onClick=${onTrace}>기록으로 따라가기</button>
        </div>
      </header>
      <${RunOrder} observed=${false} values=${{
        input: { value: cable ? runInput(cable.fromJack, shortJackLabel(cable.fromJack, groups, utilities)) : '연결별 신호' },
        condition: { value: condition || '연결별 조건' },
        delivery: { value: cable ? shortJackLabel(cable.toJack, groups, utilities) : 'Keeper 또는 그룹' },
        start: { value: cable ? wakeModeText(cable.wake) : '깨우기 설정' },
        request: { value: 'Keeper가 선택' },
        approval: { value: '필요할 때 판정' },
        result: { value: '호출별 결과' },
        end: { value: '턴 처리 상태' },
      }} />
    </section>
  `
}
