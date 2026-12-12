import { useId, type KeyboardEvent, type SyntheticEvent } from 'react'
import {
  serializeConfigValue,
  type ConfigCategorySpec,
  type ConfigFieldSpec,
  type ConfigProvenance,
  type ConfigReloadScope,
} from '../../api/config-schema'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { focusNavigationControl } from '../../lib/keyboard'
import { ROUTE } from '../../routes/paths'
import { reloadScopeNotice } from '../settings/types'
import { keeperCategoryTitle, keeperFieldCopy } from './keeper-config-copy'
import { optionalKeeperScalar, storedKeeperValue, usesAllowList, type KeeperFieldValue } from './keeper-config-value'
import { KeeperRuntimePicker } from './keeper-runtime-picker'
import './keeper-config-sections.css'

const TEXT_FIELD_ROWS = 8

// A source is worth a line only when the person acts on it: a value set for
// this Keeper alone, or one an environment variable decides. The rest hold
// what every Keeper gets, and the field already shows that value.
function fieldSourceNote(source: ConfigProvenance): string | null {
  switch (source) {
    case 'unknown': return '이 값이 어디서 왔는지 알 수 없어요'
    case 'keeper': return '이 Keeper에 따로 지정한 값이에요'
    case 'env_override': return '환경 변수가 이 값을 덮어쓰고 있어요'
    case 'default':
    case 'global':
    case 'project':
      return null
  }
}

// Whether a change takes effect by itself is part of deciding to make it, so a
// field that waits for a restart says so before preview. The other scopes
// apply on their own and stay silent.
function fieldReloadNotice(scope: ConfigReloadScope): ReturnType<typeof reloadScopeNotice> | null {
  switch (scope) {
    case 'restart_required': return reloadScopeNotice(scope)
    case 'hot_reload':
    case 'next_turn':
      return null
  }
}

// The field kind alone picks the editor. A `text` field opens in a
// `<textarea>`: an `<input type="text">` drops line breaks from its value, so
// a multi-line instruction saved from it lost every break (#55490).
function renderFieldEditor(
  field: ConfigFieldSpec, value: KeeperFieldValue, setDraft: (next: KeeperFieldValue) => void,
) {
  const currentText = value ?? ''
  const optional = optionalKeeperScalar(field)
  const edit = (text: string) => setDraft(optional && text === '' ? null : text)
  const kind = field.kind
  switch (kind.type) {
    case 'boolean':
      return html`
        <select
          className="kp-input"
          aria-label=${field.full_key}
          value=${currentText}
          onChange=${(e: SyntheticEvent) => edit((e.currentTarget as HTMLSelectElement).value)}
        >
          ${value === null && html`<option value="" disabled>${resolveCopy({ ko: '미지정', en: 'Not set' })}</option>`}
          <option value="true">${resolveCopy({ ko: '켜짐', en: 'On' })}</option>
          <option value="false">${resolveCopy({ ko: '꺼짐', en: 'Off' })}</option>
        </select>
      `
    case 'enum':
      return html`
        <select
          className="kp-input"
          aria-label=${field.full_key}
          value=${currentText}
          onChange=${(e: SyntheticEvent) => edit((e.currentTarget as HTMLSelectElement).value)}
        >
          ${(optional || value === null) && html`
            <option value="" disabled=${!optional}>
              ${!optional ? resolveCopy({ ko: '선택 필요', en: 'Select a value' })
                : field.full_key === 'keeper.network_mode'
                  ? resolveCopy({ ko: '실행 환경 기본값', en: 'Profile default' })
                  : resolveCopy({ ko: '미지정', en: 'Not set' })}
            </option>
          `}
          ${value !== null && !kind.values.includes(value) && html`<option disabled value=${value}>${value}</option>`}
          ${kind.values.map((v) => html`<option key=${v} value=${v}>${v}</option>`)}
        </select>
      `
    case 'runtime_target':
      return html`
        <${KeeperRuntimePicker}
          fullKey=${field.full_key}
          choices=${kind.values}
          value=${currentText}
          saved=${serializeConfigValue(field.current_value)}
          onPick=${setDraft}
        />
      `
    case 'text':
      return html`
        <textarea
          className="kp-textarea"
          rows=${TEXT_FIELD_ROWS}
          aria-label=${field.full_key}
          value=${currentText}
          onInput=${(e: SyntheticEvent) => setDraft((e.currentTarget as HTMLTextAreaElement).value)}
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
          aria-label=${field.full_key}
          value=${currentText}
          onInput=${(e: SyntheticEvent) => edit((e.currentTarget as HTMLInputElement).value)}
        />
      `
      if (!usesAllowList(field)) return input
      const limited = value !== null
      return html`
        <div className="kp-config-list">
          <label>
            <input
              type="checkbox"
              aria-label=${`${field.full_key} 목록으로 제한`}
              checked=${limited}
              onChange=${(event: SyntheticEvent<HTMLInputElement>) =>
                setDraft(event.currentTarget.checked ? serializeConfigValue(field.current_value) : null)}
            />
            ${resolveCopy({ ko: '목록으로 제한', en: 'Limit to a list' })}
          </label>
          ${limited && input}
          ${!limited
            ? html`<span>${resolveCopy({ ko: '사용 가능한 항목 전체', en: 'All available items' })}</span>`
            : currentText === '' && html`<span>${resolveCopy({ ko: '빈 목록 · 사용 안 함', en: 'Empty list · none allowed' })}</span>`}
        </div>
      `
    }
    default: {
      const unhandled: never = kind
      return unhandled
    }
  }
}

interface KeeperConfigSectionsProps {
  readonly categories: readonly ConfigCategorySpec[]
  readonly activeId: string
  readonly onSelect: (id: string) => void
  readonly disabled: boolean
  readonly drafts: Readonly<Record<string, KeeperFieldValue>>
  readonly onEdit: (key: string, value: KeeperFieldValue) => void
}

export function KeeperConfigSections({ categories, activeId, onSelect, drafts, onEdit, disabled }: KeeperConfigSectionsProps) {
  const id = useId()
  const active = categories.find((category) => category.id === activeId) ?? categories[0]
  if (!active) return html`<div className="kp-empty" role="status">이 Keeper에 표시할 설정이 없어요.</div>`

  return html`
    <fieldset className="kp-config-sections" disabled=${disabled} aria-busy=${disabled}>
      <div
        className="kp-config-tabs"
        role="tablist"
        aria-label="설정 카테고리"
        onKeyDown=${(event: KeyboardEvent) => focusNavigationControl(event, '[role="tab"]', 'horizontal')}
      >
        ${categories.map((category, index) => {
          const selected = category === active
          const edited = category.fields.some((field) => drafts[field.full_key] !== undefined
            && drafts[field.full_key] !== storedKeeperValue(field))
          return html`
            <button
              key=${category.id}
              id=${`${id}-tab-${index}`}
              type="button"
              role="tab"
              className="kp-tab"
              aria-selected=${selected}
              aria-controls=${`${id}-panel-${index}`}
              tabIndex=${selected ? 0 : -1}
              onClick=${() => onSelect(category.id)}
            >
              ${keeperCategoryTitle(category)}
              <span className="kp-config-count">${category.fields.length}</span>
              ${edited && html`<span className="kp-config-edit" aria-label="저장 전" title="저장 전">●</span>`}
            </button>
          `
        })}
      </div>
      ${categories.map((category, index) => html`
        <div
          key=${category.id}
          id=${`${id}-panel-${index}`}
          role="tabpanel"
          aria-labelledby=${`${id}-tab-${index}`}
          hidden=${category !== active}
        >
          ${category === active && category.fields.map((field) => {
            const key = field.full_key
            const draft = drafts[key]
            const value = draft === undefined ? storedKeeperValue(field) : draft
            const copy = keeperFieldCopy(field)
            const sourceNote = field.writable ? fieldSourceNote(field.provenance) : null
            const reloadNotice = field.writable ? fieldReloadNotice(field.reload_scope) : null
            return html`
              <div key=${key} className="kp-field-row" data-field-kind=${field.kind.type}>
                <div className="kp-config-info">
                  <div className="kp-config-label">
                    <strong>${copy.label}</strong>
                    ${copy.label !== key && html`<code>${key}</code>`}
                  </div>
                  ${copy.description && html`<${MarkdownContent} class="kp-config-description" text=${copy.description} />`}
                  ${key === 'runtime.assignments.runtime' && html`
                    <a href=${`#${ROUTE.settings}?section=routing`} target="_blank" rel="noopener">워크스페이스 라우팅 설정 ↗</a>
                  `}
                  ${key === 'keeper.board_interests' && html`
                    <a href=${`#${ROUTE.settings}?section=board`} target="_blank" rel="noopener">보드 · 기억 · 캔들 설정 ↗</a>
                  `}
                  ${sourceNote && html`<div className="kp-config-source">${sourceNote}</div>`}
                  ${reloadNotice && html`
                    <span className="kp-pill" data-tone=${reloadNotice.tone} title=${reloadNotice.detail}>${reloadNotice.label}</span>
                  `}
                </div>
                ${field.writable
                  ? renderFieldEditor(field, value, (next) => onEdit(key, next))
                  : html`<span className="kp-pill">읽기 전용 (${serializeConfigValue(field.current_value) || '없음'})</span>`}
              </div>
            `
          })}
        </div>
      `)}
    </fieldset>
  `
}
