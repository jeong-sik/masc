import { Check, Copy } from 'lucide-react'
import { useState, type KeyboardEvent, type ReactNode, type SyntheticEvent } from 'react'
import { listItemsIn, type ConfigFieldSpec as ConfigField } from '../../api/config-schema'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { configChoiceWord } from '../../lib/config-choice-words'
import { tCommon } from '../../lib/copy'
import { html } from '../../lib/html'
import { isSubmitEnter } from '../../lib/keyboard'
import { RUNTIME_TOML_PATH } from '../../routes/paths'
import { changeValueText, numberAfterSave, ReloadPill, secretValueText, variableAfterSave } from './settings-change-preview'
import type { FieldDraft } from './settings-drafts'
import { SIZES_IN_TEXT } from './settings-field-names'
import { isChanged, isOwnValue } from './settings-field-state'
import { scalesOf, unitWord } from './settings-number-format'
import { invalidNumberText, NumberInScale, type TypedNumber } from './settings-number-input'
import { NumberPicture, NumberUnitSuffix } from './settings-number-units'
import { SEARCH_ORDER_KEY, SearchOrder, searchOrderNames } from './settings-search-order'
import { SIZE_ERROR, SIZE_SCALES, sizeInKibibytes, sizeText } from './settings-size-input'

/** Stands in a box the file holds nothing for. What the server then uses is in the setting's own words. */
const EMPTY_BOX = '비어 있음'

/** Text longer than this gets the whole width of the row under its name. */
const LONG_TEXT = 40

function shownValue(field: ConfigField): string {
  if (field.secret) return secretValueText(field.current_value)
  if (field.current_value === null || field.current_value === undefined) return ''
  if (Array.isArray(field.current_value)) return field.current_value.join('\n')
  if (typeof field.current_value === 'object') return JSON.stringify(field.current_value)
  return String(field.current_value)
}

function takesWholeRow(field: ConfigField): boolean {
  if (!field.writable) return false
  if (field.full_key === SEARCH_ORDER_KEY) return true
  switch (field.kind.type) {
    case 'text':
    case 'string_list':
    case 'structured':
      return true
    case 'string':
      return shownValue(field).length > LONG_TEXT
    case 'boolean':
    case 'enum':
    case 'runtime_target':
    case 'integer':
    case 'float':
    case 'secret':
      return false
  }
}

interface FieldRowProps {
  readonly id: string
  readonly field: ConfigField
  readonly draft: FieldDraft | undefined
  readonly showKey: boolean
  /** The heading over this row already says when a save applies. */
  readonly reloadOnHeading: boolean
  readonly copied: boolean
  /** A save is on its way. */
  readonly saving: boolean
  /** Another setting of this page's schema, by its key. */
  readonly fieldOf: (fullKey: string) => ConfigField | undefined
  /** Draws the row of another setting inside this one; null when the page has no such setting. */
  readonly rowOf: (fullKey: string) => ReactNode
  /** How many settings the page leaves out until this one is on. */
  readonly wakes: number
  readonly onCopyKey: (fullKey: string) => void
  readonly onChange: (field: ConfigField, value: unknown, remove?: boolean) => void
  readonly onTypedNumber: (field: ConfigField, typed: TypedNumber) => void
  /** Drops the edit. Focus goes to the control unless the control moves it itself. */
  readonly onRevert: (fullKey: string, focus?: 'stays') => void
}

/** The button that takes an edit back, by the id of the field's control. */
export function revertButtonId(fieldId: string): string {
  return `${fieldId}-revert`
}

/** One setting on one line: its name and what it does, its control, and the way back. A number shows what it
 *  means in a picture under the line once a person starts on it, and keeps the picture, so no control moves
 *  away from under a press. */
export function SettingsFieldRow({
  id, field, draft, showKey, reloadOnHeading, copied, saving, fieldOf, rowOf, wakes, onCopyKey, onChange, onTypedNumber, onRevert,
}: FieldRowProps) {
  const [pictured, setPictured] = useState(false)
  const [typedList, setTypedList] = useState('')
  const title = field.label || field.key
  const keyShown = showKey && title !== field.full_key
  const keySpoken = !showKey && title !== field.full_key
  const isModified = draft !== undefined
  const isRemoved = draft?.op === 'remove'
  const invalidNumber = draft?.op === 'invalid_number'
  // It is about the saved value, so it goes once a person changes that.
  const problem = isModified ? undefined : field.problem
  const kind = field.kind
  const isSearchOrder = field.full_key === SEARCH_ORDER_KEY
  const errId = invalidNumber ? `${id}-error` : undefined
  // The word beside a number box (초, 바이트) is read with the number.
  // The stored text picks the box, so it does not change under what a person types.
  const storedSize = SIZES_IN_TEXT.has(field.full_key) ? sizeInKibibytes(field.current_value) : null
  const unitId = storedSize !== null
    || ((kind.type === 'integer' || kind.type === 'float') && kind.unit !== null && unitWord(kind.unit) !== null)
    ? `${id}-unit`
    : undefined
  const control = {
    id,
    'aria-labelledby': keyShown ? `${id}-label ${id}-key` : `${id}-label`,
    'aria-invalid': invalidNumber || undefined,
    'aria-describedby': [unitId, errId, field.description && `${id}-help`, problem && `${id}-problem`].filter(Boolean).join(' ') || undefined,
  }
  const display = draft === undefined
    ? shownValue(field)
    : isRemoved
      ? `(${tCommon('removed')})`
      : Array.isArray(draft.value)
        ? draft.value.join('\n')
        : String(draft.value ?? '')

  const isInt = kind.type === 'integer'
  // A byte or second count the person may type in a larger unit (MiB, 분).
  const numberUnit = kind.type === 'integer' || kind.type === 'float' ? kind.unit : null
  const scales = numberUnit === null ? null : scalesOf(numberUnit)
  const asNumber = (value: unknown) => (typeof value === 'number' && Number.isFinite(value) ? value : null)
  const currentNumber = asNumber(field.current_value)
  const defaultNumber = asNumber(field.default_value)
  // What the file holds after the save: the staged number, the default a removal restores, or nothing while the
  // box holds no number.
  const writtenNumber = draft === undefined
    ? currentNumber
    : draft.op === 'remove'
      ? defaultNumber
      : draft.op === 'set_int' || draft.op === 'set_float'
        ? asNumber(draft.value)
        : null
  // What the server uses after the save. A variable that decides the field keeps the value it has now; one a
  // removal hands it to may be unset, so what the server uses then is unknown here.
  const variable = variableAfterSave(field, isRemoved)
  const usedNumber = numberAfterSave(variable, writtenNumber, currentNumber)
  const disabled = saving

  // React leaves a number box alone while its text reads as the number it is handed. Handed the text "0", it writes
  // that over the "0.0" a person is still typing.
  const input = (numberStep: 1 | 'any' | null) => html`
    <input
      type=${field.secret ? 'password' : numberStep !== null ? 'number' : 'text'}
      ...${control}
      disabled=${disabled}
      step=${numberStep ?? undefined}
      placeholder=${field.secret ? '•••••••• (새 시크릿 입력 시 덮어씀)' : String(field.default_value ?? EMPTY_BOX)}
      value=${field.secret && !isModified ? '' : numberStep === null ? display : writtenNumber ?? display}
      onInput=${(e: SyntheticEvent) => onChange(field, (e.target as HTMLInputElement).value)}
      className="mono tnum ap-input set-field-input"
    />
  `
  // The field kind alone picks the editor. A `text` value keeps its line breaks only in a `<textarea>`; an
  // `<input>` drops them. A `string` that was stored long also gets a `<textarea>`, to be read whole.
  const editor = () => {
    switch (kind.type) {
      case 'boolean': {
        const on = draft === undefined || invalidNumber ? field.current_value === true : draft.value === true
        return html`
          <label className="ap-touch-label set-field-bool">
            <input type="checkbox" ...${control} disabled=${disabled} checked=${on}
              onChange=${(e: SyntheticEvent) => onChange(field, (e.target as HTMLInputElement).checked)} />
            <span>${on ? problem ? '켜짐 · 아직 안 됨' : '켜짐' : '꺼짐'}</span>
          </label>
        `
      }
      case 'enum':
      case 'runtime_target':
        return html`
          <select className="ap-select" ...${control} disabled=${disabled} value=${display}
            onChange=${(e: SyntheticEvent) => onChange(field, (e.target as HTMLSelectElement).value)}>
            ${kind.values.map((opt) => html`<option key=${opt} value=${opt}>${configChoiceWord(field.full_key, opt)}</option>`)}
          </select>
        `
      case 'string_list': {
        // The list has no blank line and no space at a line's end. The box keeps what a person typed while that reads
        // as the list, so the line Enter opens stays open.
        const text = listItemsIn(typedList, '\n').join('\n') === display ? typedList : display
        return html`
          <textarea rows=${3} ...${control} disabled=${disabled} value=${text}
            onInput=${(e: SyntheticEvent) => {
              const { value } = e.target as HTMLTextAreaElement
              setTypedList(value)
              onChange(field, value)
            }}
            className="mono ap-textarea set-field-textarea" />
        `
      }
      case 'text':
        return html`
          <textarea rows=${3} ...${control} disabled=${disabled} value=${display}
            onInput=${(e: SyntheticEvent) => onChange(field, (e.target as HTMLTextAreaElement).value)}
            className="mono ap-textarea set-field-textarea" />
        `
      case 'integer':
      case 'float':
        return html`
          <span className="set-number">
            ${scales !== null && numberUnit !== null && unitId !== undefined
              ? html`<${NumberInScale}
                  unit=${numberUnit}
                  scales=${scales}
                  integer=${isInt}
                  written=${writtenNumber}
                  invalid=${draft?.op === 'invalid_number' ? draft : null}
                  defaultNumber=${defaultNumber}
                  emptyLabel=${EMPTY_BOX}
                  control=${control}
                  unitId=${unitId}
                  unitLabel=${`${title} 단위`}
                  disabled=${disabled}
                  onStage=${(typed: TypedNumber) => onTypedNumber(field, typed)}
                />`
              : html`
                ${input(isInt ? 1 : 'any')}
                ${unitId !== undefined && kind.unit !== null && html`<${NumberUnitSuffix} id=${unitId} unit=${kind.unit} />`}
              `}
          </span>
        `
      case 'string':
        if (isSearchOrder) {
          return html`
            <${SearchOrder} names=${isRemoved ? [] : searchOrderNames(display)} control=${control} disabled=${disabled} fieldOf=${fieldOf} rowOf=${rowOf}
              onOrder=${(names: readonly string[]) => {
                if (names.length > 0) onChange(field, names.join(','))
                else if (isOwnValue(field)) onChange(field, null, true)
                else onRevert(field.full_key, 'stays')
              }} />
          `
        }
        if (shownValue(field).length > LONG_TEXT) {
          // One line, as an `<input>` takes it: Enter does nothing, and a pasted line break becomes a space. A value
          // the file already holds in lines keeps them.
          const oneLine = !shownValue(field).includes('\n')
          return html`
            <textarea rows=${2} ...${control} disabled=${disabled} value=${display}
              onKeyDown=${(e: KeyboardEvent) => {
                if (oneLine && isSubmitEnter(e)) e.preventDefault()
              }}
              onInput=${(e: SyntheticEvent) => {
                const { value } = e.target as HTMLTextAreaElement
                onChange(field, oneLine ? value.replace(/\n+$/, '').replace(/\n+/g, ' ') : value)
              }}
              className="mono ap-textarea set-field-textarea" />
          `
        }
        return storedSize === null || unitId === undefined ? input(null) : html`
          <span className="set-number">
            <${NumberInScale}
              unit="kibibytes"
              scales=${SIZE_SCALES}
              integer=${true}
              written=${draft === undefined ? storedSize : invalidNumber ? null : sizeInKibibytes(draft.value)}
              invalid=${draft?.op === 'invalid_number' ? draft : null}
              defaultNumber=${sizeInKibibytes(field.default_value)}
              emptyLabel=${EMPTY_BOX}
              control=${control}
              unitId=${unitId}
              unitLabel=${`${title} 단위`}
              disabled=${disabled}
              onStage=${(typed: TypedNumber) => {
                const text = typed.stored === null ? null : sizeText(typed.stored)
                if (text === null) onTypedNumber(field, { ...typed, stored: null })
                // `2g` typed over a stored `2048m` is no change.
                else onChange(field, typed.stored === storedSize ? field.current_value : text)
              }}
            />
          </span>
        `
      case 'structured':
      case 'secret':
        return input(null)
      default: {
        const unhandled: never = kind
        return unhandled
      }
    }
  }

  // A value this page cannot write says where it is set.
  const readOnly = () => html`
    <div className="set-field-readonly">
      ${field.env === null
        ? html`<a href=${`#${RUNTIME_TOML_PATH}`}>「설정 파일」에서 고치기</a>`
        : html`<span>${changeValueText(field, field.current_value)}</span><span>환경변수 <code>${field.env.name}</code></span>`}
    </div>
  `

  const isNumber = kind.type === 'integer' || kind.type === 'float'
  const canReset = draft === undefined && isOwnValue(field) && field.writable && field.table !== ''

  return html`
    <article
      data-field-key=${field.full_key}
      className=${`set-row${isModified ? ' is-modified' : ''}${takesWholeRow(field) ? ' set-row--wide' : ''}`}
      onFocus=${isNumber && !pictured ? () => setPictured(true) : undefined}
    >
      <div className="set-field-words">
        <div className="set-field-name">
          ${isRemoved || !field.writable || isSearchOrder
            ? html`<div id=${`${id}-label`} className="set-field-title" title=${field.full_key}>${title}${keySpoken && html`<span className="sr-only"> ${field.full_key}</span>`}</div>`
            : html`<label id=${`${id}-label`} className="set-field-title" htmlFor=${id} title=${field.full_key}>${title}${keySpoken && html`<span className="sr-only"> ${field.full_key}</span>`}</label>`}
          ${field.provenance === 'env_override'
            ? html`<span className="set-pill set-pill--env">환경변수</span>`
            : isChanged(field) && html`<span className="set-pill set-pill--changed">기본값과 다름</span>`}
          ${/* A row that is not edited here is not saved here either. */ field.writable && !reloadOnHeading && field.reload_scope !== 'restart_required' && html`<${ReloadPill} scope=${field.reload_scope} />`}
        </div>
        ${keyShown && html`
          <div className="set-field-key-row">
            <span id=${`${id}-key`} className="mono set-field-key">${field.full_key}</span>
            <button
              type="button"
              className="btn-ghost btn-sm set-copy-key-btn"
              title=${`${field.full_key} 복사`}
              aria-label=${`${field.full_key} 키 경로 복사`}
              onClick=${() => onCopyKey(field.full_key)}
            >
              ${copied ? html`<${Check} size=${12} aria-hidden="true" />` : html`<${Copy} size=${12} aria-hidden="true" />`}
            </button>
          </div>
        `}
        ${field.description && html`
          <div className="set-field-desc" id=${`${id}-help`}><${MarkdownContent} text=${field.description} /></div>
        `}
        ${problem && html`<div className="set-field-problem" id=${`${id}-problem`}><${MarkdownContent} text=${problem} /></div>`}
        ${wakes > 0 && html`<p className="set-field-desc">켜면 설정 ${wakes}개가 더 나옵니다.</p>`}
      </div>
      <div className="set-field-controls">
        ${isRemoved && html`
          <span className="set-field-removed">저장하면 기본값으로 돌아갑니다.</span>
          ${variable?.kind === 'if_set' && html`
            <span className="set-field-removed">
              환경변수 <span className="mono">${variable.env.name}</span> 가 설정돼 있으면 서버는 그 값을 씁니다.
            </span>
          `}
          ${variable?.kind === 'holds' && html`
            <span className="set-field-removed">
              파일에서 이 키를 지워도 서버는 환경변수 <span className="mono">${variable.env.name}</span> 값을 씁니다.
            </span>
          `}
        `}
        ${(!isRemoved || isSearchOrder) && (field.writable ? editor() : readOnly())}
        ${draft?.op === 'invalid_number' && html`
          <span id=${errId} className="ap-field-error" role="alert">${storedSize !== null ? SIZE_ERROR : invalidNumberText(draft, isInt, numberUnit)}</span>
        `}
        ${canReset && html`
          <button
            type="button"
            className="btn-ghost btn-sm set-field-btn"
            disabled=${saving}
            aria-label=${`${tCommon('resetDefault')} · ${title} (${field.full_key})`}
            onClick=${() => onChange(field, null, true)}
          >
            ${tCommon('resetDefault')}${field.shipped_value !== null ? ` · ${changeValueText(field, field.shipped_value)}` : ''}
          </button>
        `}
        ${isModified && html`
          <button
            type="button"
            id=${revertButtonId(id)}
            className="btn-ghost btn-sm set-field-btn set-field-btn--revert"
            disabled=${saving}
            aria-label=${`${tCommon('revertChange')} · ${title} (${field.full_key})`}
            onClick=${() => onRevert(field.full_key)}
          >
            ${tCommon('revertChange')}
          </button>
        `}
      </div>
      ${isNumber && (pictured || isModified) && html`
        <div className="set-field-picture">
          <${NumberPicture}
            kind=${kind}
            current=${currentNumber}
            written=${writtenNumber}
            after=${usedNumber}
            defaultValue=${defaultNumber}
            labelledBy=${`${id}-label`}
            disabled=${disabled || isRemoved}
            onChange=${(value: number) => onChange(field, value)}
          />
        </div>
      `}
    </article>
  `
}
