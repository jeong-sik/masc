import { useId, useLayoutEffect, useRef, type SyntheticEvent } from 'react'
import {
  serializeConfigValue,
  type ConfigCategorySpec,
  type ConfigFieldSpec,
  type ConfigProvenance,
  type ConfigReloadScope,
} from '../../api/config-schema'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { ROUTE } from '../../routes/paths'
import { reloadScopeNotice } from '../settings/types'
import { keeperCategoryTitle, keeperFieldCopy } from './keeper-config-copy'
import { changedKeeperField, keeperValue, optionalKeeperScalar, usesAllowList, type KeeperFieldDraft, type KeeperFieldProblem } from './keeper-config-value'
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

function unsetLabel(field: ConfigFieldSpec): string {
  if (!optionalKeeperScalar(field)) return resolveCopy({ ko: '선택 필요', en: 'Select a value' })
  switch (field.full_key) {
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
      return html`
        <select
          className="kp-input"
          ...${control}
          value=${currentText}
          onChange=${(e: SyntheticEvent) => edit((e.currentTarget as HTMLSelectElement).value)}
        >
          ${(optional || value === null) && html`
            <option value="" disabled=${!optional}>${unsetLabel(field)}</option>
          `}
          ${value !== null && !kind.values.includes(value) && html`<option disabled value=${value}>${value}</option>`}
          ${kind.values.map((v) => html`<option key=${v} value=${v}>${v}</option>`)}
        </select>
      `
    case 'runtime_target':
      return html`
        <${KeeperRuntimePicker}
          fullKey=${field.full_key}
          control=${control}
          choices=${kind.values}
          value=${currentText}
          saved=${serializeConfigValue(field.current_value)}
          onPick=${edit}
        />
      `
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
              aria-label=${`${keeperFieldCopy(field).label} ${limitLabel} (${field.full_key})`}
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
  readonly drafts: Readonly<Record<string, KeeperFieldDraft>>
  readonly problems: readonly KeeperFieldProblem[]
  readonly onEdit: (key: string, value: KeeperFieldDraft) => void
}

export function KeeperConfigSections({ categories, activeId, onSelect, drafts, problems, onEdit, disabled }: KeeperConfigSectionsProps) {
  const id = useId()
  const active = categories.find((category) => category.id === activeId) ?? categories[0]
  const tabs = useManualTabs(active?.id ?? '')
  const pendingFocus = useRef<string | null>(null)
  useLayoutEffect(() => {
    if (pendingFocus.current) {
      document.getElementById(pendingFocus.current)?.focus()
      pendingFocus.current = null
    }
  }, [active])
  const focusProblem = (field: ConfigFieldSpec) => {
    const category = categories.find((entry) => entry.fields.includes(field))
    if (!category) return
    const target = `${id}-${field.full_key}`
    if (category === active) document.getElementById(target)?.focus()
    else {
      pendingFocus.current = target
      onSelect(category.id)
    }
  }
  if (!active) return html`<div className="kp-empty" role="status">이 Keeper에 표시할 설정이 없어요.</div>`

  return html`
    <fieldset className="kp-config-sections" disabled=${disabled} aria-busy=${disabled}>
      <div className="kp-config-tabs" ...${tabs.list} aria-label="설정 카테고리">
        ${categories.map((category) => {
          const edited = category.fields.some((field) => changedKeeperField(field, drafts[field.full_key]))
          return html`
            <button
              key=${category.id}
              type="button"
              className="kp-tab"
              ...${tabs.tab(category.id)}
              onClick=${() => onSelect(category.id)}
            >
              ${keeperCategoryTitle(category)}
              <span className="kp-config-count">${category.fields.length}</span>
              ${edited && html`
                <span className="kp-config-edit" aria-hidden="true" title="저장 전">●</span>
                <span className="sr-only">저장 전</span>
              `}
            </button>
          `
        })}
      </div>
      <div ...${tabs.panel}>
        ${active.fields.map((field) => {
          const key = field.full_key
          const draft = drafts[key]
          const copy = keeperFieldCopy(field)
          const target = `${id}-${key}`
          const showKey = copy.label !== key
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
            <div key=${key} className="kp-field-row" data-field-kind=${field.kind.type}>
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
                ${key === 'runtime.assignments.runtime' && html`
                  <a href=${`#${ROUTE.settings}?section=routing`} target="_blank" rel="noopener">
                    ${resolveCopy({ ko: '워크스페이스 라우팅 설정 ↗', en: 'Workspace routing settings ↗' })}
                  </a>
                `}
                ${key === 'keeper.board_interests' && html`
                  <a href=${`#${ROUTE.settings}?section=board`} target="_blank" rel="noopener">
                    ${resolveCopy({ ko: '보드 · 기억 공통 설정 ↗', en: 'Workspace board and memory settings ↗' })}
                  </a>
                `}
                ${sourceNote && html`<div className="kp-config-source">${sourceNote}</div>`}
                ${reloadNotice && html`
                  <span className="kp-pill" data-tone=${reloadNotice.tone} title=${reloadNotice.detail}>${reloadNotice.label}</span>
                `}
              </div>
              ${field.writable
                ? renderFieldEditor(field, draft, control, (next) => onEdit(key, next))
                : html`<span className="kp-pill">읽기 전용 (${serializeConfigValue(field.current_value) || '없음'})</span>`}
            </div>
          `
        })}
      </div>
      ${problems.length > 0 && html`
        <div className="ap-error" role="alert">
          ${problems.map(({ field, message }) => html`
            <div className="kp-config-problem" key=${field.full_key}>
              <button type="button" className="btn-ghost" onClick=${() => focusProblem(field)}>
                ${keeperFieldCopy(field).label} 수정
              </button>
              <span id=${`${id}-${field.full_key}-problem`}>${message}</span>
            </div>
          `)}
        </div>
      `}
    </fieldset>
  `
}
