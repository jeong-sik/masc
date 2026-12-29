/** What can be set of one step besides its model: how hard it thinks, which accounts, and what the service leaves open. */

import { useId, useState, type ReactNode, type SyntheticEvent } from 'react'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'
import { offerOf, serviceNamed, type ModelService, type ModelSettings, type StepUse } from './model-types'
import { useModels } from './models-view'
import { accountFor, accountWords, toneOf } from './standing-words'
import { useAreHeld } from './saving'
import { ALL_EFFORTS, foundApart, howItThinks, isDescribedByHand, requiresTools, takesEffort, usesTools, type StepDraft, type Thinks } from './step-draft'
import { EFFORT_NOT_TAKEN, effortWords, NO_EFFORT, readTokens, say, tokenText } from './words'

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

/** What a model with a switch is asked for when its thinking is off can also stand as an effort. */
const isOff = (draft: StepDraft, thinks: Thinks): boolean => thinks.thinkingSwitch && draft.effort === NO_EFFORT

function EffortField({ draft, thinks, isApi, onChange }: FieldProps & { readonly thinks: Thinks; readonly isApi: boolean }) {
  const { stored } = useModels()
  const declared = offerOf(stored, draft.service, draft.model)?.unverifiedEfforts?.join(', ')
  const taken = thinks.efforts ?? ALL_EFFORTS
  const chosen = isOff(draft, thinks) ? null : draft.effort
  const isTaken = chosen === null || takesEffort(thinks, chosen)
  const efforts = isTaken ? taken : [...taken, chosen]
  if (efforts.length === 0) return null
  const label = say('추론 강도', 'Effort')
  const note = thinks.efforts
    ? isTaken ? undefined : resolveCopy(EFFORT_NOT_TAKEN)
    : declared
      ? say(
          `이 모델에 허용한 강도는 ${declared}입니다. 다른 강도를 고르면 미확인 값으로 추가합니다.`,
          `Local allowance includes ${declared}. Selecting another level adds it as unverified.`,
        )
    : isApi
      ? say(
          '이 모델의 지원 범위는 미확인입니다. 강도를 지정하면 선택한 값과 기존 단계가 쓰는 값을 이 모델의 설정에 저장합니다.',
          'Support is unverified. Choosing an effort saves it alongside the levels already in use for this model.',
        )
      : say('이 제공자는 지원하는 추론 강도를 알려 주지 않습니다.', 'This service does not specify supported reasoning effort levels.')
  return html`
    <${Field} label=${label} note=${note}>
      <${SegmentedControl}
        className="mdl-choices"
        ariaLabel=${label}
        value=${chosen ?? UP_TO_SERVICE}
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

function ThinkingField({ draft, thinks, onChange }: FieldProps & { readonly thinks: Thinks }) {
  const label = say('사고 모드', 'Thinking')
  const thinking = isOff(draft, thinks) ? false : draft.thinking
  const value: ThinkingChoice = thinking === null ? 'service' : thinking ? 'on' : 'off'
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
        onChange=${(next: ThinkingChoice) => onChange({
          ...draft,
          effort: isOff(draft, thinks) ? null : draft.effort,
          thinking: next === 'service' ? null : next === 'on',
        })}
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
    <${Field} label=${label} note=${named !== null && named.length > 1 ? say('누른 차례대로 호출합니다.', 'Called in the order you press them.') : undefined}>
      <div className="mdl-toggles" role="group" aria-label=${label}>
        ${inService > 0 && html`
          <button
            type="button" className="mdl-toggle" aria-pressed=${named === null ? 'true' : 'false'}
            onClick=${() => onChange({ ...draft, accounts: null })}
          >${say(`${service.label} 순서대로`, `As ${service.label} says`)}</button>
        `}
        ${service.accounts.map((it) => {
          const account = accountFor(stored, draft, it)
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

/**
 * What only a person can say of a model. `draft` is as they left it: what is known of its tools is not their answer. It is asked when its service does not say how large its context is, and where
 * somebody has written it down before, that can be changed.
 */
export function DescribeField({ draft, uses, onChange }: FieldProps & { readonly uses: readonly StepUse[] }) {
  const { stored } = useModels()
  const areHeld = useAreHeld()
  const offer = offerOf(stored, draft.service, draft.model)
  const saved = typeof offer?.window === 'number' ? { window: offer.window, tools: offer.takesTools } : null
  const said = draft.described ?? saved
  const size = said?.window ?? null
  // An account that was asked for its models may have said it, or the person with the name of the model.
  const [isUnsaid] = useState(saved === null && size === null)
  const tools = said?.tools ?? null
  const [typed, setTyped] = useState('')
  // It can be said again with the name, which this field has not heard of.
  const text = readTokens(typed) === size ? typed : size === null ? '' : tokenText(size)
  const inputId = useId()
  const isAsked = usesTools(stored, draft) === null
  const required = requiresTools(stored, draft, uses)
  const change = (nextText: string, nextTools: boolean | null) => {
    setTyped(nextText)
    const window = readTokens(nextText)
    onChange({ ...draft, described: window === saved?.window && nextTools === saved.tools ? null : { window, tools: nextTools } })
  }
  // One that nobody has said yet is asked for by the label. One that was taken out again is missing without a word.
  const isUnreadable = readTokens(text) === null && (!isUnsaid || text.trim() !== '')
  return html`
    <div className=${isUnsaid ? 'mdl-labelled mdl-labelled--ask' : 'mdl-labelled'}>
      <label className="mdl-label" htmlFor=${inputId}>${isUnsaid ? say('컨텍스트 크기를 적어 주세요', 'How large is its context?') : say('컨텍스트 크기', 'Context')}</label>
      <input
        id=${inputId} className="ap-input mdl-tokens" type="text" autoFocus=${isUnsaid} autoComplete="off" placeholder="200k" value=${text} readOnly=${areHeld}
        aria-invalid=${isUnreadable ? 'true' : undefined}
        onChange=${(event: SyntheticEvent<HTMLInputElement>) => change(event.currentTarget.value, tools)}
      />
      ${(isUnreadable || isUnsaid) && html`
        <p className="mdl-hint">
          ${isUnreadable
            ? say('200k, 1M, 262144처럼 적어 주세요.', 'Write it like 200k, 1M or 262144.')
            : say('이 제공자가 이 모델의 컨텍스트 크기를 알려 주지 않습니다.', 'The service does not say it for this model.')}
        </p>
      `}
      ${isAsked && html`<p className="mdl-hint">${say(
        '답변은 이 모델의 설정에 저장됩니다. 제공자에게 도구 호출을 시험하지 않습니다.',
        'Your answer is saved in the model settings. No tool call is tested with the provider.',
      )}</p>`}
      ${required && tools !== true && html`<p role="status" className="mdl-hint">${!isAsked ? say(
        '이 모델은 도구를 지원하지 않습니다. Keeper가 쓸 다른 모델을 선택하세요.',
        'This model does not support tools. Choose another model for the Keeper.',
      ) : say(
        'Keeper가 쓰는 모델입니다. 도구 지원을 확인한 뒤 저장하거나 다른 모델을 선택하세요.',
        'A Keeper uses this model. Confirm tool support before saving or choose another model.',
      )}</p>`}
      ${isAsked && html`
        <span className="mdl-label">${say('도구를 사용하는 모델입니까?', 'Does it use tools?')}</span>
        <${SegmentedControl}
          className="mdl-choices"
          ariaLabel=${say('도구를 사용하는 모델입니까?', 'Does it use tools?')}
          value=${tools === null ? '' : tools ? 'yes' : 'no'}
          options=${[{ value: 'yes', label: say('네', 'Yes') }, { value: 'no', label: say('아니요', 'No') }]}
          onChange=${(next: ToolsChoice) => change(text, next === 'yes')}
        />
      `}
    </div>
  `
}

/** The accounts a model was found on, by the names a person gave them. */
export function foundWords(settings: ModelSettings, { service, foundOn = [] }: StepDraft): BilingualCopy {
  const labels = (serviceNamed(settings, service)?.accounts ?? []).filter(({ name }) => foundOn.includes(name)).map(({ label }) => label)
  return { ko: labels.map((label) => `「${label}」`).join(', '), en: labels.map((label) => `“${label}”`).join(', ') }
}

export const passedWords = ({ ko, en }: BilingualCopy): string => say(
  `이 모델은 ${ko} 계정에서 찾았습니다. 다른 계정에 없으면 그 계정은 지나갑니다.`,
  `This model was found on ${en}. An account that does not have it is gone past.`,
)

/** Says of a model that was found on some accounts what that means for the step: it calls none of them, or others too. */
function FoundOn({ draft }: { readonly draft: StepDraft }) {
  const { stored } = useModels()
  const words = foundWords(stored, draft)
  switch (foundApart(stored, draft)) {
    case null:
      return null
    case 'calls_none':
      // It names them already, so they are off.
      return html`<p className="mdl-reach">${draft.foundOn?.every((name) => draft.accounts?.includes(name))
        ? say(`이 모델을 찾은 ${words.ko} 계정이 꺼져 있습니다. 그 계정을 켜세요.`, `${words.en}, where this model was found, is off. Turn it on.`)
        : say(`이 단계는 ${words.ko} 계정을 호출하지 않습니다. 계정에서 선택하세요.`, `This step does not call ${words.en}. Pick it under accounts.`)}</p>`
    case 'calls_others':
      return html`<p className="mdl-hint">${passedWords(words)}</p>`
  }
}

/** Values such as a temperature that go out with each call. They are written elsewhere; here they can be seen and dropped. */
function RequestField({ draft, onChange }: FieldProps) {
  return html`
    <${Field} label=${say('요청 옵션', 'Request options')}>
      <div className="mdl-toggles">
        ${draft.request.map((value) => html`
          <span key=${value.key} className="mdl-value">
            ${value.key} ${value.valueJson}
            <button
              type="button" className="mdl-value-drop"
              aria-label=${say(`${value.key} 값 제거`, `Drop ${value.key}`)}
              onClick=${() => onChange({ ...draft, request: draft.request.filter((entry) => entry.key !== value.key) })}
            ><${ShellIcon} name="x" size=${11} /></button>
          </span>
        `)}
      </div>
    <//>
  `
}

export function StepFields({ draft, use, onChange }: FieldProps & { readonly use: StepUse }) {
  const { stored } = useModels()
  const service = serviceNamed(stored, draft.service)
  const offer = offerOf(stored, draft.service, draft.model)
  const thinks = howItThinks(stored, draft)
  const hasChoice = service !== undefined && (service.accounts.length > 1 || service.accounts.some((account) => typeof account.place !== 'number'))
  return html`
    ${isDescribedByHand(offer) && html`
      <${DescribeField} key=${`${draft.service}/${draft.model}`} draft=${draft} uses=${[use]} onChange=${onChange} />
    `}
    <${EffortField} draft=${draft} thinks=${thinks} isApi=${service?.kind === 'API'} onChange=${onChange} />
    ${(thinks.thinkingSwitch || draft.thinking !== null) && html`<${ThinkingField} draft=${draft} thinks=${thinks} onChange=${onChange} />`}
    ${hasChoice && html`<${AccountsField} draft=${draft} service=${service} onChange=${onChange} />`}
    <${FoundOn} draft=${draft} />
    ${draft.request.length > 0 && html`<${RequestField} draft=${draft} onChange=${onChange} />`}
  `
}
