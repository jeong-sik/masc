/**
 * The settings home: what this workspace changed from the defaults, the path a
 * Keeper's request takes, and when a saved change applies. It edits nothing.
 * A changed value opens on its own page, and lane order is edited in the lane
 * editor.
 */

import { ArrowRight } from 'lucide-react'
import { CONFIG_RELOAD_SCOPES, type ConfigFieldSpec as ConfigField } from '../../api/config-schema'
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
}

function ChangedValues({ categories, onOpenField }: SettingsSummaryProps) {
  const rows = categories.flatMap((category) =>
    category.fields
      .filter((field) => fieldGroupOf(field) === 'changed')
      .map((field) => ({ category, field })))
  if (rows.length === 0) {
    return html`<p className="set-summary-note">모든 값이 기본값 그대로입니다.</p>`
  }
  return html`
    <ul className="set-change-cards" data-testid="settings-summary-changed">
      ${rows.map(({ category, field }) => html`
        <li key=${field.full_key} className="set-change-card" data-change-key=${field.full_key}>
          <button type="button" className="set-change-name set-summary-open"
            onClick=${() => onOpenField(category.id, field.full_key)}>
            <strong>${field.label || field.key}</strong>
            <span className="mono set-change-key">${category.label} · ${field.full_key}</span>
          </button>
          ${field.provenance === 'env_override' && html`<span className="set-pill set-pill--env">환경변수</span>`}
          <div className="set-change-values">
            <span className="mono set-change-before" title="기본값">${changeValueText(field, field.default_value)}</span>
            <${ArrowRight} size=${14} aria-label="지금 값" />
            <span className="mono set-change-after">${changeValueText(field, field.current_value)}</span>
          </div>
        </li>
      `)}
    </ul>
  `
}

function keepersOn(lane: RuntimeLaneSnapshot, assignments: readonly RuntimeAssignment[]): number {
  return assignments.filter((assignment) =>
    assignment.resolved.kind === 'lane' && assignment.resolved.id === lane.id).length
}

/** Each lane as the order its runtimes are tried in, head first. */
function RequestPath() {
  const resolved = useRuntimeResolved()
  if (resolved.kind === 'loading') return html`<p className="set-summary-note">경로를 불러오는 중…</p>`
  if (resolved.kind !== 'value') return html`<p className="set-summary-note">런타임 경로를 읽지 못했습니다.</p>`
  const { lanes, default_route: defaultRoute, assignments } = resolved.data
  if (lanes.length === 0) return html`<p className="set-summary-note">정의된 lane 이 없습니다.</p>`
  return html`
    <ul className="set-route-lanes" data-testid="settings-summary-lanes">
      ${lanes.map((lane) => {
        const keepers = keepersOn(lane, assignments)
        return html`
          <li key=${lane.id} className="set-route-lane" data-lane=${lane.id}>
            <div className="set-route-lane-head">
              <span className="mono">${lane.id}</span>
              ${lane.id === defaultRoute && html`<span className="set-pill">기본</span>`}
              ${keepers > 0 && html`<span className="set-route-keepers">Keeper ${keepers}</span>`}
            </div>
            <ol className="set-route-chain" aria-label=${`${lane.id} 후보 순서`}>
              ${lane.runtime_ids.map((runtimeId, index) => html`
                <li key=${`${index}:${runtimeId}`} className="set-route-step">
                  ${index > 0 && html`<${ArrowRight} size=${12} aria-hidden="true" />`}
                  <span className="mono set-route-runtime">${runtimeId}</span>
                </li>
              `)}
            </ol>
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
            <span className=${`set-pill set-pill--reload ${scope === 'restart_required' ? 'set-pill--restart' : 'set-pill--scope'}`}>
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
