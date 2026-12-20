/**
 * The settings home: what this workspace changed from the defaults, the path a
 * Keeper's request takes, and when a saved change applies. It edits nothing.
 * A changed value opens on its own page, and lane order is edited in the lane
 * editor.
 */

import { ArrowRight, Check, ChevronRight, Copy, Shuffle } from 'lucide-react'
import { useEffect, useRef, useState } from 'react'
import { CONFIG_RELOAD_SCOPES, type ConfigFieldSpec as ConfigField } from '../../api/config-schema'
import { RETAINED_VALUE_NOTE } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { ROUTE } from '../../routes/paths'
import { useRuntimeResolved } from '../keepers/keeper-runtime-resolved'
import type { RuntimeAssignment, RuntimeLaneSnapshot } from '../runtime/types'
import { changeValueText, reloadScopeIcon } from './settings-change-preview'
import { fieldGroupOf } from './settings-field-groups'
import { reloadScopeNotice } from './types'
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
 *  (e.g. `providers.glm-coding` → `glm-coding`,
 *  `models.deepseek-v4-pro.capabilities` → `deepseek-v4-pro · capabilities`)
 *  so summary cards remain distinguishable without exposing full TOML dot-paths. */
function summaryEntityLabel(field: ConfigField): string | null {
  const table = (field.table ?? '').trim()
  if (!table.includes('.')) return null
  const parts = table.split('.').slice(1).map((part) => part.trim()).filter(Boolean)
  return parts.length > 0 ? parts.join(' · ') : null
}

function ChangedValues({ categories, onOpenField, showKeyPath = false }: SettingsSummaryProps) {
  const [copiedKey, setCopiedKey] = useState<string | null>(null)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  useEffect(() => () => {
    if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
  }, [])
  const copyKey = (fullKey: string) => {
    void navigator.clipboard?.writeText(fullKey).catch(() => {})
    setCopiedKey(fullKey)
    if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
    copyTimerRef.current = setTimeout(() => setCopiedKey(null), 1500)
  }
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
                onClick=${() => copyKey(field.full_key)}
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

function keepersOn(lane: RuntimeLaneSnapshot, assignments: readonly RuntimeAssignment[]): number {
  return assignments.filter((assignment) =>
    assignment.resolved.kind === 'lane' && assignment.resolved.id === lane.id).length
}

/** A fixed lane walks its candidates head first, drawn as a chain. A spread
 *  lane starts each Keeper at a different candidate, so it is drawn as a set. */
function LaneCandidates({ lane }: { readonly lane: RuntimeLaneSnapshot }) {
  switch (lane.order) {
    case 'fixed':
      return html`
        <ol className="set-route-chain" aria-label=${`${lane.id} 후보 순서`}>
          ${lane.runtime_ids.map((runtimeId, index) => html`
            <li key=${`${index}:${runtimeId}`} className="set-route-step">
              ${index > 0 && html`<${ArrowRight} size=${12} aria-hidden="true" />`}
              <span className="mono set-route-runtime">${runtimeId}</span>
            </li>
          `)}
        </ol>
      `
    case 'spread_by_keeper':
      return html`
        <p className="set-route-spread">
          <${Shuffle} size=${12} aria-hidden="true" />Keeper 마다 다른 후보부터 시작합니다
        </p>
        <ul className="set-route-chain set-route-chain--spread" aria-label=${`${lane.id} 후보`}>
          ${lane.runtime_ids.map((runtimeId, index) => html`
            <li key=${`${index}:${runtimeId}`} className="set-route-step">
              <span className="mono set-route-runtime">${runtimeId}</span>
            </li>
          `)}
        </ul>
      `
  }
}

interface LaneRow {
  readonly lane: RuntimeLaneSnapshot
  readonly keepers: number
  readonly isDefault: boolean
  readonly isSpare: boolean
}

/** One line per lane: its name, what names it, and how many candidates it
 *  has. The candidates open under it; the default route starts open. */
function LaneItem({ lane, keepers, isDefault, isSpare }: LaneRow) {
  return html`
    <li className="set-route-lane" data-lane=${lane.id}>
      <details className="set-route-lane-fold" open=${isDefault}>
        <summary className="set-route-lane-head">
          <${ChevronRight} size=${12} className="set-route-chevron" aria-hidden="true" />
          <span className="mono">${lane.id}</span>
          ${isDefault && html`<span className="set-pill">기본</span>`}
          ${isSpare && html`<span className="set-pill">예비</span>`}
          ${keepers > 0 && html`<span className="set-route-keepers">Keeper ${keepers}</span>`}
          <span className="set-route-keepers">후보 ${lane.runtime_ids.length}개</span>
        </summary>
        <${LaneCandidates} lane=${lane} />
      </details>
    </li>
  `
}

/** Each lane, its Keepers and its candidates. A deployment declares dozens
 *  of lanes, so each is one line until it is opened. */
function RequestPath() {
  const resolved = useRuntimeResolved()
  switch (resolved.kind) {
    case 'loading':
      return html`<p className="set-summary-note">경로를 불러오는 중…</p>`
    case 'failed':
      return html`<p className="set-summary-note" role="alert">런타임 경로를 읽지 못했습니다: ${resolved.error.message}</p>`
    case 'absent':
    case 'unreported':
      return html`<p className="set-summary-note">런타임 경로가 없습니다${resolved.reason ? `: ${resolved.reason}` : ''}</p>`
    case 'value':
      break
  }
  const { lanes, default_route: defaultRoute, spare_lane: spareLane, assignments } = resolved.data
  if (lanes.length === 0) return html`<p className="set-summary-note">정의된 lane 이 없습니다.</p>`
  return html`
    ${resolved.refreshError && html`<p className="set-summary-note">${RETAINED_VALUE_NOTE}</p>`}
    <ul className="set-route-lanes" data-testid="settings-summary-lanes">
      ${lanes.map((lane) => html`
        <${LaneItem}
          key=${lane.id}
          lane=${lane}
          keepers=${keepersOn(lane, assignments)}
          isDefault=${lane.id === defaultRoute}
          isSpare=${lane.id === spareLane}
        />
      `)}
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
      <section className="set-summary-part" aria-labelledby="settings-summary-route-h">
        <div className="set-summary-head">
          <h3 id="settings-summary-route-h">요청이 가는 길</h3>
          <a className="btn-ghost" href=${`#${ROUTE.runtimeLanes}`}>lane 편집</a>
        </div>
        <${RequestPath} />
      </section>
      <section className="set-summary-part" aria-labelledby="settings-summary-reload-h">
        <h3 id="settings-summary-reload-h">저장한 값이 반영되는 때</h3>
        <${ReloadLegend} />
      </section>
    </div>
  `
}
