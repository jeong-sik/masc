import { useEffect, useId, useState, type ChangeEvent } from 'react'
import { ArrowRight, Check, ChevronRight, CircleStop, Clock3, Globe2, Send, UserRound, X } from 'lucide-react'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { formatDisplayJson } from '../../lib/display-json'
import { html } from '../../lib/html'
import type { DecisionControls } from './connector-decision-read'
import type { TimelineDecision } from './connector-decision-model'
import type { InputAnswer, InputField, InputRequest, InputResponse } from './connector-input'
import { emptyForm, fieldValue, formAnswer, validateField, type FieldEdit } from './connector-input-draft'
import './connector-input-panel.css'

const hints = {
  email: 'name@example.org',
  uri: 'https://example.org',
  'date-time': '2026-12-15T09:00:00+09:00',
  date: 'YYYY-MM-DD',
}

function fieldNote(field: InputField) {
  const range = (low: number | undefined, high: number | undefined, unit: string) => {
    if (low !== undefined && high !== undefined) return low === high ? low + unit : low + '–' + high + unit
    if (low !== undefined) return low + unit + ' 이상'
    return high === undefined ? '' : high + unit + ' 이하'
  }
  if (field.type === 'array') return range(field.minItems, field.maxItems, '개') || '여러 개 선택'
  if (field.type === 'string') return range(field.minLength, field.maxLength, '자')
  if (field.type === 'boolean') return ''
  return [field.type === 'integer' ? '정수' : '숫자', range(field.minimum, field.maximum, '')].filter(Boolean).join(' · ')
}

// Quoted escapes keep wire values distinguishable in both visual and
// accessible labels, even for empty, whitespace-only or bidi choices.
function choiceText(value: string) {
  if (value && !/^\s|\s$|\s\s|["\\]|[^\S ]|[\p{Cc}\p{Cf}]/u.test(value)) return value
  return formatDisplayJson(value).replace(/[ \p{Z}\p{Cc}\p{Cf}]/gu, ch =>
    ch.split('').map(unit => '\\u' + unit.charCodeAt(0).toString(16).padStart(4, '0')).join(''))
}

function Field({ field, value, edit, update }: {
  field: InputField
  value: FieldEdit
  edit: boolean
  update: (value: FieldEdit) => void
}) {
  const id = useId()
  const label = field.title?.trim() ? field.title : field.name
  const note = fieldNote(field)
  const validation = validateField(field, value)
  const error = (edit || value !== undefined) && 'error' in validation ? validation.error : null
  const choices = field.type === 'boolean'
    ? [{ title: '예', value: true }, { title: '아니요', value: false }] : field.options
  const number = field.type === 'number' || field.type === 'integer'
  const freeText = field.type === 'string' && !field.format && !choices
  const canBeEmpty = freeText && !field.minLength
  const input = {
    inputMode: number ? 'decimal' : field.format === 'uri' ? 'url' : field.format === 'email' ? 'email' : undefined,
    'aria-labelledby': id,
    'aria-required': field.required,
    'aria-invalid': !!error,
    'aria-describedby': error ? id + '-error' : field.description ? id + '-help' : undefined,
    autoComplete: 'off', spellCheck: false, autoCapitalize: 'off',
    value: value === undefined ? '' : String(value),
    placeholder: field.format ? hints[field.format] : field.required ? undefined : '미입력 시 생략',
    onChange: (event: ChangeEvent<HTMLInputElement | HTMLTextAreaElement>) => update(event.currentTarget.value),
  }
  return html`
    <div className="ci-field" data-wide=${field.type === 'array' || (choices?.length ?? 0) > 2}>
      <div className="ci-label">
        <span id=${id}><bdi>${label}</bdi>${field.required && html`<span className="ci-required" aria-label="필수"> *</span>`}</span>
        ${label !== field.name && html`<code dir="auto">${field.name}</code>`}
        ${note && html`<small>${note}</small>`}
        ${canBeEmpty && value === undefined && html`<button type="button" className="ci-clear"
          aria-label=${label + ' 빈 문자열로 설정'} onClick=${() => update('')}>빈 값</button>`}
        ${freeText && value === '' && html`<small>빈 문자열 전달</small>`}
        ${!field.required && value !== undefined && html`<button type="button" className="ci-clear"
          aria-label=${label + ' 응답 제외'} onClick=${() => update(undefined)}>제외</button>`}
      </div>
      ${field.description && html`<p id=${id + '-help'}><bdi>${field.description}</bdi></p>`}
      ${choices ? html`<div className="ci-options" role="group" aria-labelledby=${id} aria-describedby=${input['aria-describedby']} aria-invalid=${!!error}>
        ${choices.map((option, index) => {
          const choice = option.value
          const many = field.type === 'array'
          const prior = Array.isArray(value) ? value : []
          const picked = many ? prior.includes(choice) : value === choice
          const toggle = () => {
            if (many && typeof choice === 'string') {
              update(picked ? prior.filter(v => v !== choice) : [...prior, choice])
            } else update(picked ? undefined : choice)
          }
          return html`<button type="button" key=${index} aria-pressed=${picked} onClick=${toggle}>
            <span className="ct-check" data-multiple=${many}>${picked && html`<${Check} size=${12} aria-hidden="true" />`}</span>
            <bdi>${choiceText(option.title || String(choice))}</bdi>
            ${typeof choice === 'string' && option.title && choice !== option.title && html`<code dir="auto">${choiceText(choice)}</code>`}
          </button>`
        })}
        ${field.type === 'array' && (field.minItems ?? 0) === 0 && html`
          <button type="button" aria-pressed=${Array.isArray(value) && value.length === 0}
            onClick=${() => update([])}>선택 없음</button>`}
      </div>` : freeText ? html`<textarea rows=${2} ...${input} />`
        : html`<input type="text" ...${input} />`}
      ${error && html`<small className="ci-error" id=${id + '-error'}>${error}</small>`}
    </div>`
}

function Remaining({ expires }: { expires: number }) {
  const [now, setNow] = useState(() => performance.now())
  useEffect(() => {
    const id = setInterval(() => setNow(performance.now()), 1000)
    return () => clearInterval(id)
  }, [expires])
  const seconds = Math.max(0, Math.ceil((expires - now) / 1000))
  return html`<span className="ci-time" role="timer">
    <${Clock3} size=${14} aria-hidden="true" />
    ${seconds > 0 ? Math.floor(seconds / 60) + ':' + String(seconds % 60).padStart(2, '0') + ' 남음' : '시간 초과'}
  </span>`
}

export function ConnectorInputPanel({ item, row, controls }: {
  item: InputRequest
  row: TimelineDecision
  controls: DecisionControls
}) {
  const { prompt } = item
  const forms = prompt.kind === 'forms' ? prompt.forms : []
  const drafts = controls.inputDrafts.get(row.id)
  const answers = forms.map((form, index) => formAnswer(form, drafts?.get(index) ?? emptyForm))
  const complete = answers.every((answer): answer is InputAnswer => answer !== null)
  const send = (response: InputResponse) => void controls.submit(row, { kind: 'input', response })
  const willing = controls.canWrite(row)
  const submitting = controls.sending === row.id
  return html`<div className="ct-input">
    <div className="ci-source">
      <span><${Globe2} size=${14} aria-hidden="true" /><bdi>${item.server}</bdi></span>
      <span><${UserRound} size=${14} aria-hidden="true" />계정 <bdi>${item.account}</bdi></span>
      <${Remaining} expires=${item.expires} />
    </div>
    <details className="ci-original">
      <summary><${ChevronRight} size=${14} aria-hidden="true" />호출 내용 <code>${item.tool}</code></summary>
      <${StructuredPayloadView}
        value=${item.arguments}
        defaultCollapsed=${false}
        redactSecrets=${false}
        testId="connector-input-arguments"
      />
    </details>
    <fieldset disabled=${!willing || !controls.fresh(row) || controls.sending !== null}>
      ${prompt.kind === 'state' && html`<p className="ci-message">이 서비스가 다음 단계를 기다리고 있습니다. 같은 요청을 이어서 실행하시겠습니까?</p>`}
      ${forms.map((form, i) => {
        const draft = drafts?.get(i) ?? emptyForm
        return html`<section className="ci-part" key=${i}>
          <div className="ci-part-heading">
            <p className="ci-message"><bdi>${form.message}</bdi></p>
            ${forms.length > 1 && html`<button type="button" className="ci-skip" aria-pressed=${draft.declined}
              onClick=${() => controls.inputDrafts.update(row.id, i, prev => ({ ...prev, declined: !prev.declined }))}>
              ${draft.declined ? '거절 취소' : '이 질문 거절'}</button>`}
          </div>
          ${draft.declined ? html`<small>이 질문에는 거절 의사를 보냅니다.</small>` : form.fields.length > 0 && html`
            <div className="ci-grid">${form.fields.map(field => html`
              <${Field} key=${field.name} field=${field} edit=${draft.edits.has(field.name)} value=${fieldValue(field, draft)}
                update=${(value: FieldEdit) => controls.inputDrafts.update(row.id, i, prior => ({
                  ...prior, edits: new Map(prior.edits).set(field.name, value),
                }))} />`)}
            </div>`}
        </section>`
      })}
      ${willing && html`
        ${forms.length > 0 && html`<p className="ci-disclosure">답변은 위 서버에 전달됩니다. 비밀번호·토큰·결제 정보는 입력하지 마세요.</p>`}
        <div className="ct-submit">
          <span><button type="button" title="서비스에 답하지 않고 중단" onClick=${() => send('stop')}>
            <${CircleStop} size=${14} aria-hidden="true" />여기서 중단</button></span>
          ${forms.length === 1 && html`<button type="button" data-action="deny" onClick=${() => send([{ action: 'decline' }])}>
            <${X} size=${14} aria-hidden="true" />거절 전달</button>`}
          <button type="button" data-action="send" disabled=${!complete}
            onClick=${() => { if (complete) send(prompt.kind === 'state' ? 'resume' : answers) }}>
            <${prompt.kind === 'state' ? ArrowRight : Send} size=${14} aria-hidden="true" />
            ${submitting ? '전송 중…' : prompt.kind === 'state' ? '이어서 실행' : '응답 보내기'}
          </button>
        </div>`}
    </fieldset>
  </div>`
}
