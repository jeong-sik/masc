/**
 * The settings home: what this workspace changed from the defaults, and when a
 * saved change applies. It edits nothing. A changed value opens on its own page.
 */

import { ArrowRight, Check, Copy } from 'lucide-react'
import { CONFIG_RELOAD_SCOPES, type ConfigFieldSpec as ConfigField } from '../../api/config-schema'
import { html } from '../../lib/html'
import { changeValueText, reloadScopeIcon } from './settings-change-preview'
import { fieldGroupOf } from './settings-field-groups'
import { reloadScopeNotice } from './types'
import { useCopyConfigKey } from './use-copy-config-key'
import './settings-summary.css'

export interface SummaryCategory {
  readonly id: string
  readonly label: string
  readonly fields: readonly ConfigField[]
}

interface SettingsSummaryProps {
  readonly categories: readonly SummaryCategory[]
  readonly onOpenField: (categoryId: string, fullKey: string) => void
  readonly showKeyPath?: boolean
}

/** What a changed value is set against: the value this build ships where
 *  the file writes another, else the default an environment value replaces. */
function valueBefore(field: ConfigField): unknown {
  switch (field.value_state) {
    case 'written_unlike_shipped':
      return field.shipped_value
    case 'optional_unset':
    case 'inherited':
    case 'written_as_shipped':
    case 'written_unshipped':
      return field.default_value
  }
}

/** Characters a long value keeps whole at its end: the file name of a
 *  credential path, the last segment of an id. */
const KEPT_TAIL = 16
const graphemes = new Intl.Segmenter(undefined, { granularity: 'grapheme' })
const isSpace = (grapheme: string | undefined) => grapheme !== undefined && /^\s+$/u.test(grapheme)

/** Split a value where its last {@link KEPT_TAIL} characters begin, counting
 *  what a reader sees as one character (an emoji, a decomposed Hangul
 *  syllable). The parts joined are the value as written. Each part is a box
 *  of its own and a box drops the spaces at its edges, so the cut steps back
 *  over a run of spaces before it: the head never ends in a space, and a tail
 *  that starts with one says so, for the space to be drawn as a gap. */
export function splitForTail(text: string): { readonly head: string; readonly tail: string; readonly tailAfterSpace: boolean } {
  const parts = Array.from(graphemes.segment(text), (part) => part.segment)
  let cut = Math.max(0, parts.length - KEPT_TAIL)
  while (cut > 0 && isSpace(parts[cut - 1])) cut -= 1
  return {
    head: parts.slice(0, cut).join(''),
    tail: parts.slice(cut).join(''),
    tailAfterSpace: cut > 0 && isSpace(parts[cut]),
  }
}

/** A value on one line that gives way in its middle, so two paths that differ
 *  only near the end still read apart. The head and tail together are the
 *  whole value, so a screen reader and a copy get all of it. */
export function ValueOnOneLine({ text, className, spokenPrefix }: {
  readonly text: string
  readonly className: string
  readonly spokenPrefix: string
}) {
  const { head, tail, tailAfterSpace } = splitForTail(text)
  return html`
    <span className=${`mono set-change-value ${className}`} title=${text}>
      ${spokenPrefix !== '' && html`<span className="sr-only">${spokenPrefix}</span>`}
      <span className="set-change-head">${head}</span>
      <span className=${tailAfterSpace ? 'set-change-tail set-change-tail--spaced' : 'set-change-tail'}>${tail}</span>
    </span>
  `
}

/** Short human entity/section name for dotted tables
 *  (e.g. `exec.ssh.pools.build` → `ssh · pools · build`)
 *  so summary cards remain distinguishable without exposing full TOML dot-paths. */
function summaryEntityLabel(field: ConfigField): string | null {
  const table = (field.table ?? '').trim()
  if (!table.includes('.')) return null
  const parts = table.split('.').slice(1).map((part) => part.trim()).filter(Boolean)
  return parts.length > 0 ? parts.join(' · ') : null
}

function ChangedValues({ categories, onOpenField, showKeyPath = false }: SettingsSummaryProps) {
  const { copiedKey, copyConfigKey } = useCopyConfigKey()
  const rows = categories.flatMap((category) =>
    category.fields
      .filter((field) => fieldGroupOf(field) === 'changed')
      .map((field) => ({ category, field })))
  if (rows.length === 0) {
    return html`<p className="set-summary-note">모든 값이 기본값 그대로입니다.</p>`
  }
  return html`
    <ul className="set-change-cards" data-testid="settings-summary-changed">
      ${rows.map(({ category, field }) => {
        const before = changeValueText(field, valueBefore(field))
        const now = changeValueText(field, field.current_value)
        const copied = copiedKey === field.full_key
        const entity = summaryEntityLabel(field)
        return html`
        <li key=${field.full_key} className="set-change-card" data-change-key=${field.full_key}>
          <div className="set-change-card-head">
            <button type="button" className="set-change-name set-summary-open"
              title=${`${category.label} · ${field.full_key}`}
              onClick=${() => onOpenField(category.id, field.full_key)}>
              <strong>${field.label || field.key}</strong>
              ${showKeyPath
                ? html`<span className="mono set-change-key">${category.label} · ${field.full_key}</span>`
                : html`<span className="set-change-category">${entity ? `${category.label} · ${entity}` : category.label}</span>`}
            </button>
            <div className="set-change-card-actions">
              ${field.provenance === 'env_override' && html`<span className="set-pill set-pill--env">환경변수</span>`}
              <button
                type="button"
                className="btn-ghost btn-sm set-copy-key-btn"
                title=${`${field.full_key} 복사`}
                aria-label=${`${field.full_key} 키 경로 복사`}
                onClick=${() => void copyConfigKey(field.full_key)}
              >
                ${copied
                  ? html`<${Check} size=${12} aria-hidden="true" />`
                  : html`<${Copy} size=${12} aria-hidden="true" />`}
              </button>
            </div>
          </div>
          <div className="set-change-values">
            <${ValueOnOneLine} text=${before} className="set-change-before" spokenPrefix="기본값 " />
            <${ArrowRight} size=${14} role="img" aria-label="지금 값" />
            <${ValueOnOneLine} text=${now} className="set-change-after" spokenPrefix="" />
          </div>
        </li>
      `
      })}
    </ul>
  `
}

function ReloadLegend() {
  return html`
    <ul className="set-reload-legend">
      ${CONFIG_RELOAD_SCOPES.map((scope) => {
        const notice = reloadScopeNotice(scope)
        const Icon = reloadScopeIcon(scope)
        return html`
          <li key=${scope} className="set-reload-legend-item">
            <span className=${`set-pill set-pill--reload ${scope === 'restart_required' ? 'set-pill--restart' : ''}`}>
              <${Icon} size=${12} aria-hidden="true" />${notice.label}
            </span>
            <span className="set-summary-note">${notice.detail}</span>
          </li>
        `
      })}
    </ul>
  `
}

export function SettingsSummary(props: SettingsSummaryProps) {
  return html`
    <div className="set-summary" data-testid="settings-summary">
      <section className="set-summary-part" aria-labelledby="settings-summary-changed-h">
        <h3 id="settings-summary-changed-h">기본값과 다른 값</h3>
        <${ChangedValues} ...${props} />
      </section>
      <section className="set-summary-part" aria-labelledby="settings-summary-reload-h">
        <h3 id="settings-summary-reload-h">저장한 값이 반영되는 때</h3>
        <${ReloadLegend} />
      </section>
    </div>
  `
}
