import { ArrowRight, Clock, RotateCw, Zap } from 'lucide-react'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import type {
  ConfigFieldSpec as ConfigField,
  ConfigPatchChange,
  ConfigReloadScope,
} from '../../api/config-schema'
import { reloadScopeNotice } from './types'

export function reloadScopeIcon(scope: ConfigReloadScope) {
  switch (scope) {
    case 'hot_reload': return Zap
    case 'next_turn': return Clock
    case 'restart_required': return RotateCw
  }
}

const SECRET_MASK = '••••••••'
const EMPTY_TEXT = '비어 있음'

/** Whether a secret field holds a value. The server sends a stored secret as
 *  `{ kind: 'secret_state', configured }`, set or not; an edit not saved yet is
 *  the typed text. */
function secretIsSet(value: unknown): boolean {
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
  if (Array.isArray(value)) return value.length === 0 ? EMPTY_TEXT : value.join(', ')
  if (typeof value === 'object') return JSON.stringify(value)
  return String(value)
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

/** What a save does, one card per field: the value now, the value after, and
 *  when the server starts using it. A removed key falls back to the default. */
export function ChangeCards({ changes }: { readonly changes: readonly FieldChange[] }) {
  return html`
    <ul className="set-change-cards" data-testid="settings-change-cards">
      ${changes.map(({ field, change }) => {
        const removed = change.op === 'remove'
        const after = removed ? field.default_value : change.value
        const reload = reloadScopeNotice(field.reload_scope)
        const ReloadIcon = reloadScopeIcon(field.reload_scope)
        return html`
          <li key=${field.full_key} className="set-change-card" data-change-key=${field.full_key}>
            <div className="set-change-name">
              <strong>${field.label || field.key}</strong>
              <span className="mono set-change-key">${field.full_key}</span>
            </div>
            <div className="set-change-values">
              <span className="mono set-change-before">${changeValueText(field, field.current_value)}</span>
              <${ArrowRight} size=${14} role="img" aria-label="바뀐 뒤" />
              <span className="mono set-change-after">
                ${changeValueText(field, after)}${removed ? ' (기본값)' : ''}
              </span>
            </div>
            <span
              className=${`set-pill set-pill--reload ${field.reload_scope === 'restart_required' ? 'set-pill--restart' : 'set-pill--scope'}`}
              title=${reload.detail}
            >
              <${ReloadIcon} size=${12} aria-hidden="true" />${reload.label}
            </span>
          </li>
        `
      })}
    </ul>
  `
}
