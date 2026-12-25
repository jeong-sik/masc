import { ArrowRight, Clock, RotateCw, Zap } from 'lucide-react'
import { configChoiceWord } from '../../lib/config-choice-words'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import type {
  ConfigEnvBinding,
  ConfigFieldSpec as ConfigField,
  ConfigPatchChange,
  ConfigReloadScope,
} from '../../api/config-schema'
import { reloadScopeNotice } from './types'
import { formatNumberInUnit } from './settings-number-format'

const RELOAD_ICON = { hot_reload: Zap, next_turn: Clock, restart_required: RotateCw } as const satisfies Record<ConfigReloadScope, unknown>

/** When the server starts using a saved value. */
export function ReloadPill({ scope }: { readonly scope: ConfigReloadScope }) {
  const notice = reloadScopeNotice(scope)
  const Icon = RELOAD_ICON[scope]
  return html`
    <span className=${`set-pill set-pill--reload${scope === 'restart_required' ? ' set-pill--restart' : ''}`} title=${notice.detail}>
      <${Icon} size=${12} aria-hidden="true" />${notice.label}
    </span>
  `
}

const SECRET_MASK = '••••••••'
const EMPTY_TEXT = '비어 있음'

/** Whether a secret field holds a value. The server sends a stored secret as
 *  `{ kind: 'secret_state', configured }`, set or not; an edit not saved yet is
 *  the typed text. */
export function secretIsSet(value: unknown): boolean {
  if (isRecord(value) && value.kind === 'secret_state') return value.configured === true
  return typeof value === 'string' && value !== ''
}

/** A secret as the page shows it: set or empty, never the value. */
export function secretValueText(value: unknown): string {
  return secretIsSet(value) ? SECRET_MASK : EMPTY_TEXT
}

/** A value as a person reads it: a switch is on or off, an empty value says
 *  so, and a secret never shows. */
export function changeValueText(field: ConfigField, value: unknown): string {
  if (field.secret) return secretValueText(value)
  if (value === null || value === undefined || value === '') return EMPTY_TEXT
  if (typeof value === 'boolean') return value ? '켜짐' : '꺼짐'
  if (typeof value === 'number' && (field.kind.type === 'integer' || field.kind.type === 'float')) {
    const word = configChoiceWord(field.full_key, String(value))
    return word === String(value) ? formatNumberInUnit(value, field.kind.unit) : word
  }
  if (Array.isArray(value)) return value.length === 0 ? EMPTY_TEXT : value.join(', ')
  if (typeof value === 'object') return JSON.stringify(value)
  return configChoiceWord(field.full_key, String(value))
}

export interface FieldChange {
  readonly field: ConfigField
  readonly change: ConfigPatchChange
}

/** Each staged change with the field it edits. A change whose field the
 *  schema no longer lists has nothing to compare with and is left out. */
export function fieldChanges(
  fields: readonly ConfigField[],
  staged: Readonly<Record<string, ConfigPatchChange>>,
): readonly FieldChange[] {
  const byKey = new Map(fields.map((field) => [field.full_key, field]))
  return Object.entries(staged).flatMap(([fullKey, change]) => {
    const field = byKey.get(fullKey)
    return field ? [{ field, change }] : []
  })
}

/** A variable that decides a field after a save instead of the file. */
export type VariableAfterSave =
  /** It is set and decides the field now, so the server keeps the value the
   *  field has now. */
  | { readonly kind: 'holds'; readonly env: ConfigEnvBinding }
  /** A removal hands the field from the file to the variable. The server
   *  sends a variable's value only while the file lacks the key, so whether
   *  it is set, and to what, is unknown here. */
  | { readonly kind: 'if_set'; readonly env: ConfigEnvBinding }

/** The variable that decides a field after a save that writes or removes
 *  its key, or null when the file does. */
export function variableAfterSave(field: ConfigField, removes: boolean): VariableAfterSave | null {
  if (field.env === null) return null
  const env = field.env
  switch (env.precedence) {
    case 'env_over_file':
      return field.provenance === 'env_override' ? { kind: 'holds', env } : null
    case 'file_over_env':
      // A key the file writes wins, so only a removal can hand it over.
      if (!removes) return null
      switch (field.provenance) {
        // The file lacks the key and the variable decides it now.
        case 'env_override': return { kind: 'holds', env }
        // The file lacks the key and the variable was not set.
        case 'default': return null
        // The file holds the key, which hides the variable.
        case 'global':
        case 'project':
        case 'keeper':
        case 'unknown':
          return { kind: 'if_set', env }
      }
  }
}

/** The number the server uses after a save that leaves `written` in the
 *  file, or null when a variable the page cannot see may decide it. */
export function numberAfterSave(
  variable: VariableAfterSave | null,
  written: number | null,
  current: number | null,
): number | null {
  if (variable === null) return written
  switch (variable.kind) {
    case 'holds': return current
    case 'if_set': return null
  }
}

/** What a save does, one card per field: the value now, the value the file
 *  holds after it, and when the server starts using it. A removed key falls
 *  back to the default; a variable that decides instead is named. */
export function ChangeCards({ changes }: { readonly changes: readonly FieldChange[] }) {
  return html`
    <ul className="set-change-cards" data-testid="settings-change-cards">
      ${changes.map(({ field, change }) => {
        const removed = change.op === 'remove'
        const after = removed ? field.default_value : change.value
        const variable = variableAfterSave(field, removed)
        // The reload badge follows the name, so it takes the first row's auto
        // column at its own width. After the full-width rows it fell into the
        // wide column and stretched across the card.
        return html`
          <li key=${field.full_key} className="set-change-card" data-change-key=${field.full_key}>
            <div className="set-change-name">
              <strong>${field.label || field.key}</strong>
              <span className="mono set-change-key">${field.full_key}</span>
            </div>
            <${ReloadPill} scope=${field.reload_scope} />
            <div className="set-change-values">
              <span className="mono set-change-before">${changeValueText(field, field.current_value)}</span>
              <${ArrowRight} size=${14} role="img" aria-label="바뀐 뒤" />
              <span className=${`mono set-change-after${variable ? ' is-held' : ''}`}>
                ${changeValueText(field, after)}${removed ? ' (기본값)' : ''}
              </span>
            </div>
            ${variable?.kind === 'holds' && html`
              <p className="set-change-note">
                환경변수 <span className="mono">${variable.env.name}</span> 가 이 칸을 정합니다.
                저장하면 파일만 바뀌고, 서버는 그 환경변수를 지울 때까지 지금 값을 씁니다.
              </p>
            `}
            ${variable?.kind === 'if_set' && html`
              <p className="set-change-note">
                환경변수 <span className="mono">${variable.env.name}</span> 가 설정돼 있으면 서버는 기본값 대신 그 값을 씁니다.
              </p>
            `}
          </li>
        `
      })}
    </ul>
  `
}
