/**
 * `[I]` Channel 3 Historical Incidents Read-Only Quick-Peek Content.
 *
 * Strictly isolated from Channel 2 Live SSOT (`viewProvenance` / `observerConnected`):
 * records transport/SSE/stream-gap errors without overwriting live fleet health.
 */

import { html } from '../lib/html'
import { type ReactElement, useState, type SyntheticEvent } from 'react'
import {
  clearDismissedIncidents,
  dismissIncident,
  historicalIncidents,
} from './shell-state'

function formatClock(ts: number): string {
  const d = new Date(ts)
  const hh = String(d.getHours()).padStart(2, '0')
  const mm = String(d.getMinutes()).padStart(2, '0')
  const ss = String(d.getSeconds()).padStart(2, '0')
  return `${hh}:${mm}:${ss}`
}

export function IncidentsOverlayBody(): ReactElement {
  const [filter, setFilter] = useState('')
  const [showDismissed, setShowDismissed] = useState(false)
  const all = historicalIncidents.value

  const q = filter.trim().toLowerCase()
  const filtered = all.filter((item) => {
    if (!showDismissed && item.dismissed) return false
    if (!q) return true
    return (
      item.summary.toLowerCase().includes(q)
      || item.source.toLowerCase().includes(q)
      || (item.detail?.toLowerCase().includes(q) ?? false)
    )
  })
  const dismissedCount = all.filter((i) => i.dismissed).length

  return html`
    <div className="ap-qpeek-stack" data-testid="incidents-overlay">
      <div className="ap-inc-toolbar">
        <input
          type="search"
          className="ap-input"
          placeholder="Filter incidents by source or message…"
          aria-label="장애 이력 필터"
          value=${filter}
          onInput=${(e: SyntheticEvent) => setFilter((e.currentTarget as HTMLInputElement).value)}
        />
        <label className="ap-inc-toggle">
          <input
            type="checkbox"
            checked=${showDismissed}
            onChange=${(e: SyntheticEvent) => setShowDismissed((e.currentTarget as HTMLInputElement).checked)}
          />
          <span>숨김 포함 (${dismissedCount})</span>
        </label>
        ${dismissedCount > 0 && html`
          <button type="button" className="btn-ghost" onClick=${clearDismissedIncidents}>
            숨김 비우기
          </button>
        `}
      </div>

      ${filtered.length === 0
        ? html`<p className="ap-muted">기록된 장애 이력이 없습니다.</p>`
        : html`
            <ul className="ap-qpeek-list">
              ${filtered.map((item) => html`
                <li
                  key=${item.id}
                  className=${`ap-qpeek-card ap-inc-card ap-inc--${item.severity}${item.dismissed ? ' is-dismissed' : ''}`}
                >
                  <div className="ap-qpeek-card-top">
                    <span className="ap-inc-sev">${item.severity.toUpperCase()}</span>
                    <span className="mono ap-muted">${item.source}</span>
                    <span className="mono ap-muted tnum">${formatClock(item.ts)}</span>
                  </div>
                  <div className="ap-inc-summary">${item.summary}</div>
                  ${item.detail && html`<pre className="ap-inc-detail mono">${item.detail}</pre>`}
                  ${!item.dismissed && html`
                    <div className="ap-inc-actions">
                      <button
                        type="button"
                        className="btn-ghost"
                        onClick=${() => dismissIncident(item.id)}
                      >
                        숨김
                      </button>
                    </div>
                  `}
                </li>
              `)}
            </ul>
          `}
    </div>
  `
}
