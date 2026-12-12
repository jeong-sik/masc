import { useId, type KeyboardEvent, type SyntheticEvent } from 'react'
import {
  serializeConfigValue,
  type ConfigCategorySpec,
  type ConfigFieldSpec,
  type ConfigProvenance,
  type ConfigReloadScope,
} from '../../api/config-schema'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import { focusNavigationControl } from '../../lib/keyboard'
import { ROUTE } from '../../routes/paths'
import { reloadScopeNotice } from '../settings/types'
import { keeperCategoryTitle, keeperFieldCopy } from './keeper-config-copy'
import { KeeperRuntimePicker } from './keeper-runtime-picker'
import './keeper-config-sections.css'

const TEXT_FIELD_ROWS = 8

// A source is worth a line only when the person acts on it: a value set for
// this Keeper alone, or one an environment variable decides. The rest hold
// what every Keeper gets, and the field already shows that value.
function fieldSourceNote(source: ConfigProvenance): string | null {
  switch (source) {
    case 'unknown': return '이 값이 어디서 왔는지 알 수 없어요'
    case 'keeper': return '기본값 대신 이 Keeper 에 따로 정한 값이에요'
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
function renderFieldEditor(field: ConfigFieldSpec, currentText: string, setDraft: (value: string) => void) {
  const kind = field.kind
  switch (kind.type) {
    case 'boolean':
      return html`
        <select
          className="kp-input"
          aria-label=${field.full_key}
          value=${currentText || 'false'}
          onChange=${(e: SyntheticEvent) => setDraft((e.currentTarget as HTMLSelectElement).value)}
        >
          <option value="true">true</option>
          <option value="false">false</option>
        </select>
      `
    case 'enum':
      return html`
        <select
          className="kp-input"
          aria-label=${field.full_key}
          value=${currentText}
          onChange=${(e: SyntheticEvent) => setDraft((e.currentTarget as HTMLSelectElement).value)}
        >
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
    case 'secret':
      return html`
        <input
          type=${field.secret ? 'password' : 'text'}
          className="kp-input"
          aria-label=${field.full_key}
          value=${currentText}
          onInput=${(e: SyntheticEvent) => setDraft((e.currentTarget as HTMLInputElement).value)}
        />
      `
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
  readonly drafts: Readonly<Record<string, string>>
  readonly onEdit: (key: string, value: string) => void
}

export function KeeperConfigSections({ categories, activeId, onSelect, drafts, onEdit }: KeeperConfigSectionsProps) {
  const id = useId()
  const active = categories.find((category) => category.id === activeId) ?? categories[0]
  if (!active) return html`<div className="kp-empty" role="status">이 Keeper에 표시할 설정이 없어요.</div>`

  return html`
    <div className="kp-config-sections">
      <div
        className="kp-config-tabs"
        role="tablist"
        aria-label="설정 카테고리"
        onKeyDown=${(event: KeyboardEvent) => focusNavigationControl(event, '[role="tab"]', 'horizontal')}
      >
        ${categories.map((category, index) => {
          const selected = category === active
          const edited = category.fields.some((field) => drafts[field.full_key] !== undefined
            && drafts[field.full_key] !== serializeConfigValue(field.current_value))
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
            const currentText = drafts[key] ?? serializeConfigValue(field.current_value)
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
                  ? renderFieldEditor(field, currentText, (value) => onEdit(key, value))
                  : html`<span className="kp-pill">읽기 전용 (${serializeConfigValue(field.current_value) || '없음'})</span>`}
              </div>
            `
          })}
        </div>
      `)}
    </div>
  `
}
