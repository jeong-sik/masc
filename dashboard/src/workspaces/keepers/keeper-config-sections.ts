import { Plus } from 'lucide-react'
import { useEffect, useId, useLayoutEffect, useRef, useState, type RefObject, type SyntheticEvent } from 'react'
import {
  serializeConfigValue,
  type ConfigCategorySpec,
  type ConfigFieldSpec,
  type ConfigProvenance,
  type ConfigReloadScope,
} from '../../api/config-schema'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { configChoiceWord } from '../../lib/config-choice-words'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { openScreenLabel } from '../../routes/screen-name'
import { SettingsLink } from '../settings/settings-link'
import { reloadScopeNotice } from '../settings/types'
import { INSTRUCTIONS_FIELD, keeperCategoryTitle, keeperFieldCopy, NATIVE_TOOLS_FIELD, NATIVE_WITHOUT_LIMITS, SCREEN_FOR_ALL, SETTING_FOR_ALL } from './keeper-config-copy'
import { changedKeeperField, choiceFits, isDockerLimit, keeperChoiceWord, keeperValue, optionalKeeperScalar, usesAllowList, type KeeperFieldDraft, type KeeperFieldProblem } from './keeper-config-value'
import { APPROVAL_WORDS } from './keeper-tool-approval-modes'
import './keeper-config-sections.css'

const TEXT_FIELD_ROWS = 8

/** What a person opens this page for, above the fold also while it is as it came. */
const ALWAYS_SHOWN: ReadonlySet<string> = new Set([INSTRUCTIONS_FIELD, 'keeper.activation_mode'])

// A source is worth a line only when the person acts on it, as when an
// environment variable decides the value. What this Keeper changed stands above
// the fold and the rest below it, which says where those values are from.
function fieldSourceNote(source: ConfigProvenance): string | null {
  switch (source) {
    case 'unknown': return '출처 미확인'
    case 'env_override': return '환경 변수가 우선 적용됩니다.'
    case 'keeper':
    case 'default':
    case 'global':
    case 'project':
      return null
  }
}

// The save bar says a change is used from the next turn. A field that is used
// at another time says so on its own row.
function fieldReloadNotice(scope: ConfigReloadScope): ReturnType<typeof reloadScopeNotice> | null {
  switch (scope) {
    case 'restart_required':
    case 'hot_reload':
      return reloadScopeNotice(scope)
    case 'next_turn':
      return null
  }
}

function unsetLabel(field: ConfigFieldSpec): string {
  if (!optionalKeeperScalar(field)) return resolveCopy({ ko: '선택 필요', en: 'Select a value' })
  switch (field.full_key) {
    case 'keeper.group': return resolveCopy({ ko: '그룹 없음', en: 'No group' })
    case 'keeper.network_mode': return resolveCopy({ ko: '실행 환경 기본값', en: 'Profile default' })
    case 'keeper.microvm_backend': return resolveCopy({ ko: '미지정 (macOS만 기본값 제공)', en: 'Not set (default on macOS only)' })
    default: return resolveCopy({ ko: '미지정', en: 'Not set' })
  }
}

interface ControlAttributes {
  readonly id: string
  readonly 'aria-labelledby': string
  readonly 'aria-describedby': string | undefined
  readonly 'aria-invalid': boolean | undefined
}

function renderFieldEditor(
  field: ConfigFieldSpec,
  draft: KeeperFieldDraft | undefined,
  control: ControlAttributes,
  setDraft: (next: KeeperFieldDraft) => void,
  /** Whether a choice of a list goes with what else is chosen. */
  fits: (choice: string) => boolean,
  wordOf: (choice: string) => string,
) {
  const value = keeperValue(field, draft)
  const currentText = value ?? ''
  const optional = optionalKeeperScalar(field)
  const edit = (text: string) => setDraft({ text, remove: optional && text === '' })
  const kind = field.kind
  switch (kind.type) {
    case 'boolean':
      return html`
        <select
          className="kp-input"
          ...${control}
          value=${currentText}
          onChange=${(e: SyntheticEvent) => edit((e.currentTarget as HTMLSelectElement).value)}
        >
          ${value === null && html`<option value="" disabled>${resolveCopy({ ko: '미지정', en: 'Not set' })}</option>`}
          <option value="true">${resolveCopy({ ko: '켜짐', en: 'On' })}</option>
          <option value="false">${resolveCopy({ ko: '꺼짐', en: 'Off' })}</option>
        </select>
      `
    case 'enum':
    case 'runtime_target': {
      const choices = kind.values.filter(fits)
      return html`
        <select
          className="kp-input"
          ...${control}
          value=${currentText}
          onChange=${(e: SyntheticEvent) => edit((e.currentTarget as HTMLSelectElement).value)}
        >
          ${(optional || currentText === '') && html`
            <option value="" disabled=${!optional}>${unsetLabel(field)}</option>
          `}
          ${currentText !== '' && !choices.includes(currentText) && html`
            <option disabled value=${currentText}>${configChoiceWord(field.full_key, currentText)} · ${resolveCopy({ ko: '목록에 없음', en: 'Unavailable' })}</option>
          `}
          ${choices.map((v) => html`<option key=${v} value=${v}>${wordOf(v)}</option>`)}
        </select>
      `
    }
    case 'text':
      return html`
        <textarea
          className="kp-textarea"
          rows=${TEXT_FIELD_ROWS}
          ...${control}
          value=${currentText}
          onInput=${(e: SyntheticEvent) => edit((e.currentTarget as HTMLTextAreaElement).value)}
        />
      `
    case 'integer':
    case 'float':
    case 'string':
    case 'string_list':
    case 'structured':
    case 'secret': {
      const input = html`
        <input
          type=${field.secret ? 'password' : 'text'}
          className="kp-input"
          placeholder=${isDockerLimit(field) ? resolveCopy({ ko: '작업 공간 기본값 사용', en: 'Use workspace default' }) : undefined}
          ...${control}
          value=${currentText}
          onInput=${(e: SyntheticEvent) => edit((e.currentTarget as HTMLInputElement).value)}
        />
      `
      if (!usesAllowList(field)) return input
      const limited = value !== null
      const limitLabel = resolveCopy({ ko: '목록으로 제한', en: 'Limit to a list' })
      return html`
        <div className="kp-config-list">
          <label>
            <input
              type="checkbox"
              id=${`${control.id}-limit`}
              aria-label=${`${keeperFieldCopy(field).label} ${limitLabel}`}
              aria-describedby=${control['aria-describedby']}
              checked=${limited}
              onChange=${(event: SyntheticEvent<HTMLInputElement>) =>
                setDraft({ text: draft?.text ?? serializeConfigValue(field.current_value), remove: !event.currentTarget.checked })}
            />
            ${limitLabel}
          </label>
          ${limited && input}
          ${!limited
            ? html`<span>${resolveCopy({ ko: '사용 가능한 항목 전체', en: 'All available items' })}</span>`
            : currentText === '' && html`<span>${resolveCopy({ ko: '빈 목록 · 하나도 포함하지 않음', en: 'Empty list · none included' })}</span>`}
        </div>
      `
    }
    default: {
      const unhandled: never = kind
      return unhandled
    }
  }
}

export function isKeeperFieldCustomized(
  field: ConfigFieldSpec,
  draft: KeeperFieldDraft | undefined,
): boolean {
  if (changedKeeperField(field, draft)) return true
  if (field.provenance === 'keeper' || field.provenance === 'env_override') return true
  return field.value_state === 'written_unlike_shipped' || field.value_state === 'written_unshipped'
}

interface KeeperConfigSectionsProps {
  readonly categories: readonly ConfigCategorySpec[]
  /** The group an address asked for. */
  readonly askedFor: string | null
  /** The group already brought into view for that address. The page keeps it, so settings that are read again do not pull the person back. */
  readonly broughtTo: RefObject<string | null>
  readonly disabled: boolean
  readonly showKeys: boolean
  /** The Keeper asks in its chat, and then its client's own tools only read, whatever is chosen for them. */
  readonly asksInChat: boolean
  readonly drafts: Readonly<Record<string, KeeperFieldDraft>>
  readonly problems: readonly KeeperFieldProblem[]
  readonly onEdit: (field: ConfigFieldSpec, value: KeeperFieldDraft) => void
}

/** The fields of this group stand right under the card's own title. */
const UNDER_THE_CARD_TITLE = 'keepers_autonomy'

/** Every group of a Keeper's settings, one under another: they are saved together, so they are read together. */
export function KeeperConfigSections({ categories, askedFor, broughtTo, drafts, problems, onEdit, disabled, showKeys, asksInChat }: KeeperConfigSectionsProps) {
  const id = useId()
  const [openDefaults, setOpenDefaults] = useState<ReadonlySet<string>>(new Set())
  // The settings above the folds that were edited there. Such a row stays when its text is what the file says again:
  // it would leave with the caret in it.
  const [editedAbove, setEditedAbove] = useState<ReadonlySet<string>>(new Set())
  const pendingFocus = useRef<string | null>(null)
  useLayoutEffect(() => {
    if (pendingFocus.current) {
      document.getElementById(pendingFocus.current)?.focus()
      pendingFocus.current = null
    }
  }, [openDefaults])
  useEffect(() => {
    if (askedFor === null || broughtTo.current === askedFor) return
    broughtTo.current = askedFor
    const group = document.getElementById(`${id}-group-${askedFor}`)
    group?.focus({ preventScroll: true })
    group?.scrollIntoView?.({ block: 'start' })
  }, [id, askedFor, broughtTo])
  const focusProblem = (field: ConfigFieldSpec) => {
    const category = categories.find((entry) => entry.fields.includes(field))
    if (!category) return
    const target = `${id}-${field.full_key}`
    const drawn = document.getElementById(target)
    if (drawn) drawn.focus()
    else {
      pendingFocus.current = target
      setOpenDefaults((prev) => new Set(prev).add(category.id))
    }
  }
  const allFields = categories.flatMap(({ fields }) => fields)
  if (categories.length === 0) return html`<div className="kp-empty" role="status">이 Keeper에 표시할 설정이 없습니다.</div>`

  const renderFieldRow = (field: ConfigFieldSpec, firstLimit: ConfigFieldSpec | undefined, edit: (next: KeeperFieldDraft) => void) => {
    const key = field.full_key
    const draft = drafts[key]
    const copy = keeperFieldCopy(field)
    const forAll = SETTING_FOR_ALL[key]
    const screenForAll = SCREEN_FOR_ALL[key]
    const target = `${id}-${key}`
    const showKey = showKeys && copy.label !== key
    const unrestricted = usesAllowList(field) && keeperValue(field, draft) === null
    const invalid = problems.some((problem) => problem.field === field)
    const control: ControlAttributes = {
      id: target,
      'aria-labelledby': showKey ? `${target}-label ${target}-key` : `${target}-label`,
      'aria-describedby': [
        invalid && `${target}-problem`,
        copy.description && `${target}-help`,
      ].filter(Boolean).join(' ') || undefined,
      'aria-invalid': invalid || undefined,
    }
    const sourceNote = field.writable ? fieldSourceNote(field.provenance) : null
    const reloadNotice = field.writable ? fieldReloadNotice(field.reload_scope) : null
    return html`
      <div key=${key} className="kp-field-row" data-field-key=${key} data-field-kind=${field.kind.type}>
        <div className="kp-config-info">
          <div className="kp-config-label">
            ${field.writable
              ? html`<label id=${`${target}-label`} htmlFor=${unrestricted ? `${target}-limit` : target}><strong>${copy.label}</strong></label>`
              : html`<strong>${copy.label}</strong>`}
            ${showKey && html`<code id=${`${target}-key`}>${key}</code>`}
          </div>
          ${copy.description && html`
            <div id=${`${target}-help`}><${MarkdownContent} class="kp-config-description" text=${copy.description} /></div>
          `}
          ${forAll && html`<${SettingsLink} page=${forAll.page} section=${forAll.section} newTab />`}
          ${field === firstLimit && html`
            <div>${resolveCopy({ ko: '비운 한도는 작업 공간 기본값을 따릅니다.', en: 'Blank limits use workspace defaults.' })}</div>
            <${SettingsLink} page="sandbox" section="container" newTab />
          `}
          ${screenForAll && html`<a href=${`#${screenForAll}`} target="_blank" rel="noopener">${openScreenLabel(screenForAll)} ↗</a>`}
          ${key === NATIVE_TOOLS_FIELD && asksInChat && keeperValue(field, draft) === NATIVE_WITHOUT_LIMITS && html`
            <div className="ap-error sev-warn" role="status" data-testid="keeper-native-held-back">지금은 「${configChoiceWord(key, 'read')}」으로 씁니다. 아래 「대화 중 승인」을 「${APPROVAL_WORDS.yolo}」으로 바꿔야 「${configChoiceWord(key, NATIVE_WITHOUT_LIMITS)}」 쓰고, 그때는 승인 없이 명령을 실행하고 파일을 고칩니다.</div>
          `}
          ${sourceNote && html`<div className="kp-config-source">${sourceNote}</div>`}
          ${reloadNotice && html`
            <span className="kp-pill" data-tone=${reloadNotice.tone} title=${reloadNotice.detail}>${reloadNotice.label}</span>
          `}
        </div>
        ${field.writable
          ? renderFieldEditor(field, draft, control, edit,
              (choice) => choiceFits(field, choice, allFields, drafts),
              (choice) => keeperChoiceWord(field, choice, allFields, drafts))
          : html`<span className="kp-pill">읽기 전용 (${serializeConfigValue(field.current_value) || '없음'})</span>`}
      </div>
    `
  }

  const renderGroup = (category: ConfigCategorySpec) => {
    const defaultsOpen = openDefaults.has(category.id)
    // While the defaults fold is open, partition by static customization state
    // so typing into a default field never moves the row and steals focus.
    const shown: ConfigFieldSpec[] = []
    const folded: ConfigFieldSpec[] = []
    for (const field of category.fields) {
      const promoted = isKeeperFieldCustomized(field, defaultsOpen ? undefined : drafts[field.full_key])
      if (promoted || editedAbove.has(field.full_key) || ALWAYS_SHOWN.has(field.full_key)) shown.push(field)
      else folded.push(field)
    }
    // One link stays with the first visible limit, including when all four
    // settings start inside the defaults disclosure.
    const firstLimit = shown.find(isDockerLimit) ?? folded.find(isDockerLimit)
    return html`
      <section key=${category.id} id=${`${id}-group-${category.id}`} tabIndex=${-1} className="kp-config-group" aria-label=${keeperCategoryTitle(category)} data-group=${category.id}>
        ${category.id !== UNDER_THE_CARD_TITLE && html`<h4>${keeperCategoryTitle(category)}</h4>`}
        ${shown.map((field) => renderFieldRow(field, firstLimit, (next) => {
          setEditedAbove((keys) => keys.has(field.full_key) ? keys : new Set(keys).add(field.full_key))
          onEdit(field, next)
        }))}
        ${folded.length > 0 && html`
          <div className="kp-config-defaults-section" data-testid="keeper-config-defaults-disclosure">
            <div className="kp-config-defaults-head">
              <button
                type="button"
                className="kp-config-defaults-toggle"
                aria-expanded=${defaultsOpen ? 'true' : 'false'}
                data-testid="keeper-config-defaults-toggle"
                onClick=${() => setOpenDefaults((prev) => {
                  const next = new Set(prev)
                  if (defaultsOpen) next.delete(category.id)
                  else next.add(category.id)
                  return next
                })}
              >
                <${Plus} size=${14} aria-hidden="true" />
                <span>${defaultsOpen
                  ? `기본값 그대로인 설정 ${folded.length}개 접기`
                  : `기본값 그대로인 설정 ${folded.length}개 펼치기`}</span>
              </button>
              ${!defaultsOpen && html`<span className="kp-config-defaults-names">${folded.map((field) => keeperFieldCopy(field).label).join(', ')}</span>`}
            </div>
            ${defaultsOpen && folded.map((field) => renderFieldRow(field, firstLimit, (next) => onEdit(field, next)))}
          </div>
        `}
      </section>
    `
  }

  return html`
    <fieldset className="kp-config-sections" disabled=${disabled} aria-busy=${disabled}>
      ${categories.map(renderGroup)}
      ${problems.length > 0 && html`
        <div className="ap-error">
          ${problems.map(({ field, message }) => {
            const label = keeperFieldCopy(field).label
            return html`
              <div className="kp-config-problem" key=${field.full_key}>
                <button type="button" className="btn-ghost" onClick=${() => focusProblem(field)}>
                  ${label} 수정
                </button>
                <span id=${`${id}-${field.full_key}-problem`} role="alert">
                  <span className="sr-only">${label}: </span>${message}
                </span>
              </div>
            `
          })}
        </div>
      `}
    </fieldset>
  `
}
