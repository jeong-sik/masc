import { html } from '../../lib/html'
import { approvalRuleLabel } from '../../lib/patchbay-approval-labels'
import './patchbay-connector-filter.css'
import { EFFECT_FILTER_PREFIX, effectFilterLabel, parseEffectFilter } from '../../patchbay/patchbay-effect-filter'

interface Props {
  readonly value: string
  /** The kinds the server lets a cable name. */
  readonly effects: readonly string[]
  readonly disabled: boolean
  readonly onChange: (value: string) => void
}

export function ToolEffects({ value, effects, disabled, onChange }: Props) {
  const filter = parseEffectFilter(value)
  if (disabled) {
    return html`
      <div className="pb-connector-filter" data-testid="pb-cable-effects">
        검토할 호출 <strong>${effectFilterLabel(value)}</strong>
      </div>
    `
  }
  const chosen = filter.kind === 'these' ? filter.effects : []
  // A kind the server does not list stays in view, so it can be taken out.
  const listed = [...effects, ...chosen.filter((name) => !effects.includes(name))]
  return html`
    <fieldset className="pb-connector-filter" data-testid="pb-cable-effects">
      <legend>검토할 호출</legend>
      <div>
        <button type="button" className="pb-seg-item" aria-pressed=${filter.kind === 'every'}
          onClick=${() => onChange('any')}>모든 호출</button>
        ${listed.map((name) => {
          const checked = chosen.includes(name)
          return html`
            <label key=${name}>
              <input type="checkbox" checked=${checked} disabled=${checked && chosen.length === 1}
                onChange=${() => onChange(`${EFFECT_FILTER_PREFIX}${
                  listed.filter((other) => other === name ? !checked : chosen.includes(other)).join(',')}`)} />
              ${approvalRuleLabel(name)}
            </label>
          `
        })}
      </div>
      <p>심판은 명령, 코드 질의, 웹 검색과 열기, 채널에 올리는 글·반응·스레드·음성, Keeper 폴더 밖의 파일 쓰기, 연결한 서비스의 도구, Keeper를 비우거나 멈추는 일, 샌드박스를 켜고 끄는 일을 검토합니다. 명령은 무엇을 하든 「코드 실행」입니다.</p>
      <p>나머지는 심판을 거치지 않고 실행됩니다. Board 글, 작업 만들기, 다른 Keeper에게 보내는 메시지와 넘기는 일, 예약, 위키, 브라우저, 산출물 공개, Add-on 도구, 연결한 서비스의 문서나 REST 주소를 읽는 일, Keeper 폴더와 기억에 저장하는 일이 그렇습니다.</p>
      <p>케이블이 켜져 있는 동안 이 Keeper는 클라이언트가 직접 잇는 MCP 서버를 쓰지 않습니다. 클라이언트에 딸린 도구로는 읽기만 합니다.</p>
      ${filter.kind === 'unreadable' && html`<p role="status">${value}: 읽을 수 없는 조건입니다. 다시 골라 주세요.</p>`}
    </fieldset>
  `
}
