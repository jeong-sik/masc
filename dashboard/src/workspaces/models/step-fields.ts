/** What can be set of one step besides its model: how hard it thinks, which accounts, and what the service leaves open. */

import { useId, useState, type ReactNode, type SyntheticEvent } from 'react'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'
import { offerOf, serviceNamed, type ModelOffer, type ModelService, type StepUse } from './model-types'
import { useModels } from './models-view'
import { accountWords, toneOf } from './standing-words'
import { asksWindow, usesTools, type StepDraft } from './step-draft'
import { effortWords, readTokens, say, tokenWords } from './words'

/** Every effort a write may name, for a service that does not say which ones it takes. */
const ALL_EFFORTS = ['none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max', 'ultra'] as const
/** The segment that leaves a value to the service. No effort is an empty text. */
const UP_TO_SERVICE = ''

interface FieldProps {
  readonly draft: StepDraft
  readonly onChange: (draft: StepDraft) => void
}

function Field({ label, note, children }: { readonly label: string; readonly note?: string; readonly children: ReactNode }) {
  return html`
    <div className="mdl-labelled">
      <span className="mdl-label">${label}</span>
      ${children}
      ${note && html`<p className="mdl-hint">${note}</p>`}
    </div>
  `
}

function EffortField({ draft, offer, onChange }: FieldProps & { readonly offer: ModelOffer | undefined }) {
  const taken: readonly string[] = offer?.efforts ?? ALL_EFFORTS
  const isTaken = draft.effort === null || taken.includes(draft.effort)
  const efforts = isTaken ? taken : [...taken, draft.effort]
  if (efforts.length === 0) return null
  const label = say('추론 강도', 'Effort')
  const note = offer?.efforts
    ? isTaken ? undefined : say('이 모델이 받지 않는 강도입니다. 다른 것을 고르세요.', 'This model does not take it. Choose another one.')
    : say('이 서비스는 받는 강도를 알려 주지 않습니다.', 'This service does not say which ones it takes.')
  return html`
    <${Field} label=${label} note=${note}>
      <${SegmentedControl}
        className="mdl-choices"
        ariaLabel=${label}
        value=${draft.effort ?? UP_TO_SERVICE}
        options=${[
          { value: UP_TO_SERVICE, label: resolveCopy(effortWords(null)) },
          ...efforts.map((effort) => ({ value: effort, label: effort })),
        ]}
        onChange=${(effort: string) => onChange({ ...draft, effort: effort === UP_TO_SERVICE ? null : effort })}
      />
    <//>
  `
}

type ThinkingChoice = 'service' | 'on' | 'off'

function ThinkingField({ draft, onChange }: FieldProps) {
  const label = say('생각하기', 'Thinking')
  const value: ThinkingChoice = draft.thinking === null ? 'service' : draft.thinking ? 'on' : 'off'
  return html`
    <${Field} label=${label}>
      <${SegmentedControl}
        className="mdl-choices"
        ariaLabel=${label}
        value=${value}
        options=${[
          { value: 'service', label: resolveCopy(effortWords(null)) },
          { value: 'on', label: say('켜기', 'On') },
          { value: 'off', label: say('끄기', 'Off') },
        ]}
        onChange=${(next: ThinkingChoice) => onChange({ ...draft, thinking: next === 'service' ? null : next === 'on' })}
      />
    <//>
  `
}

/** The accounts, pressed in the order they are called in. With none pressed the step follows its service. */
function AccountsField({ draft, service, onChange }: FieldProps & { readonly service: ModelService }) {
  const { stored, now } = useModels()
  const label = say('계정', 'Accounts')
  const named = draft.accounts
  const inService = service.accounts.filter((account) => typeof account.place === 'number').length
  const press = (name: string) => {
    if (named === null) return onChange({ ...draft, accounts: [name] })
    const rest = named.filter((entry) => entry !== name)
    onChange({ ...draft, accounts: rest.length === named.length ? [...named, name] : rest.length === 0 ? null : rest })
  }
  return html`
    <${Field} label=${label} note=${named !== null && named.length > 1 ? say('누른 차례대로 부릅니다.', 'Called in the order you press them.') : undefined}>
      <div className="mdl-toggles" role="group" aria-label=${label}>
        ${inService > 0 && html`
          <button
            type="button" className="mdl-toggle" aria-pressed=${named === null ? 'true' : 'false'}
            onClick=${() => onChange({ ...draft, accounts: null })}
          >${say(`${service.label} 순서대로`, `As ${service.label} says`)}</button>
        `}
        ${service.accounts.map((account) => {
          const at = named?.indexOf(account.name) ?? -1
          return html`
            <button
              key=${account.name} type="button" className="mdl-toggle" aria-pressed=${at >= 0 ? 'true' : 'false'}
              title=${resolveCopy(accountWords(stored, service, account, now))}
              onClick=${() => press(account.name)}
            >
              ${at >= 0 && named !== null && named.length > 1
                ? html`<span className="mdl-toggle-no tnum">${at + 1}</span>`
                : html`<span className="mdl-dot" data-tone=${toneOf(account.enabled, account.standing)} aria-hidden="true" />`}
              ${account.label}
            </button>
          `
        })}
      </div>
    <//>
  `
}

type ToolsChoice = 'yes' | 'no' | ''

/** What only a person can say of a model: asked when its service does not say how large its window is. */
export function DescribeField({ draft, uses, onChange }: FieldProps & { readonly uses: readonly StepUse[] }) {
  const { shown } = useModels()
  const [text, setText] = useState(() => (draft.described ? tokenWords(draft.described.window) : ''))
  const [choice, setChoice] = useState<ToolsChoice>(() => (draft.described === null ? '' : draft.described.tools ? 'yes' : 'no'))
  const inputId = useId()
  const known = usesTools(shown, draft, uses)
  const change = (nextText: string, nextChoice: ToolsChoice) => {
    setText(nextText)
    setChoice(nextChoice)
    const window = readTokens(nextText)
    const tools = known ?? (nextChoice === '' ? null : nextChoice === 'yes')
    onChange({ ...draft, described: window !== null && tools !== null ? { window, tools } : null })
  }
  const isUnreadable = text.trim() !== '' && readTokens(text) === null
  return html`
    <div className="mdl-labelled mdl-labelled--ask">
      <label className="mdl-label" htmlFor=${inputId}>${say('컨텍스트 크기를 적어 주세요', 'How large is its context?')}</label>
      <input
        id=${inputId} className="ap-input mdl-tokens" type="text" autoFocus=${true} autoComplete="off" placeholder="200k" value=${text}
        aria-invalid=${isUnreadable ? 'true' : undefined}
        onChange=${(event: SyntheticEvent<HTMLInputElement>) => change(event.currentTarget.value, choice)}
      />
      <p className="mdl-hint">
        ${isUnreadable
          ? say('200k, 1M, 262144 처럼 적어 주세요.', 'Write it like 200k, 1M or 262144.')
          : say('이 서비스가 이 모델의 컨텍스트 크기를 알려 주지 않습니다.', 'The service does not say it for this model.')}
      </p>
      ${uses.includes('order') && html`<p className="mdl-hint">${say('Keeper는 도구를 씁니다. 도구를 쓰는 모델만 넣으세요.', 'Keepers use tools, so choose a model that takes them.')}</p>`}
      ${known === null && html`
        <span className="mdl-label">${say('도구를 쓰는 모델인가요?', 'Does it use tools?')}</span>
        <${SegmentedControl}
          className="mdl-choices"
          ariaLabel=${say('도구를 쓰는 모델인가요?', 'Does it use tools?')}
          value=${choice}
          options=${[{ value: 'yes', label: say('네', 'Yes') }, { value: 'no', label: say('아니요', 'No') }]}
          onChange=${(next: ToolsChoice) => change(text, next)}
        />
      `}
    </div>
  `
}

/** Values such as a temperature that go out with each call. They are written elsewhere; here they can be seen and dropped. */
function RequestField({ draft, onChange }: FieldProps) {
  return html`
    <${Field} label=${say('함께 보내는 값', 'Sent along')}>
      <div className="mdl-toggles">
        ${draft.request.map((value) => html`
          <span key=${value.key} className="mdl-value">
            ${value.key} ${value.valueJson}
            <button
              type="button" className="mdl-value-drop"
              aria-label=${say(`${value.key} 값 빼기`, `Drop ${value.key}`)}
              onClick=${() => onChange({ ...draft, request: draft.request.filter((entry) => entry.key !== value.key) })}
            ><${ShellIcon} name="x" size=${11} /></button>
          </span>
        `)}
      </div>
    <//>
  `
}

export function StepFields({ draft, use, onChange }: FieldProps & { readonly use: StepUse }) {
  const { shown } = useModels()
  const service = serviceNamed(shown, draft.service)
  const offer = offerOf(shown, draft.service, draft.model)
  const hasChoice = service !== undefined && (service.accounts.length > 1 || service.accounts.some((account) => typeof account.place !== 'number'))
  return html`
    ${asksWindow(shown, draft) && html`
      <${DescribeField} key=${`${draft.service}/${draft.model}`} draft=${draft} uses=${[use]} onChange=${onChange} />
    `}
    <${EffortField} draft=${draft} offer=${offer} onChange=${onChange} />
    ${(offer?.thinkingSwitch || draft.thinking !== null) && html`<${ThinkingField} draft=${draft} onChange=${onChange} />`}
    ${hasChoice && html`<${AccountsField} draft=${draft} service=${service} onChange=${onChange} />`}
    ${draft.request.length > 0 && html`<${RequestField} draft=${draft} onChange=${onChange} />`}
  `
}
