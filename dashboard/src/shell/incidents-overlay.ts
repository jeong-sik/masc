/**
 * `[I]` Channel 3 Historical Incidents Read-Only Quick-Peek Content.
 *
 * Strictly isolated from Channel 2 Live SSOT (`viewProvenance` / `observerConnected`):
 * records transport/SSE/stream-gap errors without overwriting live fleet health.
 */

import { html } from '../lib/html'
import {
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactElement,
  useEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { isDismissEscape } from '../lib/keyboard'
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
  const filterRef = useRef<HTMLInputElement>(null)
  const listRef = useRef<HTMLUListElement>(null)
  const pendingFocusRef = useRef<{ readonly nextId: string | null } | null>(null)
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

  useEffect(() => {
    const pending = pendingFocusRef.current
    if (!pending) return
    pendingFocusRef.current = null
    if (pending.nextId !== null) {
      const buttons = listRef.current?.querySelectorAll<HTMLButtonElement>('[data-incident-dismiss]')
      const match = buttons
        ? Array.from(buttons).find((btn) => btn.dataset.incidentDismiss === pending.nextId)
        : undefined
      const target = match ?? buttons?.[0] ?? null
      if (target?.isConnected) {
        target.focus()
        return
      }
    }
    if (filterRef.current?.isConnected) {
      filterRef.current.focus()
    }
  }, [all, showDismissed, q])

  const handleDismiss = (id: string) => {
    const dismissible = filtered.filter((item) => !item.dismissed)
    const idx = dismissible.findIndex((item) => item.id === id)
    const remaining = dismissible.filter((item) => item.id !== id)
    const next = idx >= 0
      ? (remaining[idx] ?? remaining[idx - 1] ?? null)
      : (remaining[0] ?? null)
    pendingFocusRef.current = { nextId: next?.id ?? null }
    dismissIncident(id)
  }

  const handleClearDismissed = () => {
    pendingFocusRef.current = { nextId: null }
    clearDismissedIncidents()
  }

  const handleClearFilter = () => {
    setFilter('')
    filterRef.current?.focus()
  }

  return html`
    <div className="ap-qpeek-stack" data-testid="incidents-overlay">
      <div className="ap-inc-toolbar">
        <input
          ref=${filterRef}
          type="search"
          enterKeyHint="search"
          className="ap-input"
          data-testid="incidents-filter-input"
          placeholder="Filter incidents by source or message…"
          aria-label="장애 이력 필터"
          value=${filter}
          onInput=${(e: SyntheticEvent) => setFilter((e.currentTarget as HTMLInputElement).value)}
          onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
            if (!isDismissEscape(e) || filter === '') return
            e.preventDefault()
            e.stopPropagation()
            e.nativeEvent.stopPropagation()
            setFilter('')
          }}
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
          <button type="button" className="btn-ghost" onClick=${handleClearDismissed}>
            숨김 비우기
          </button>
        `}
      </div>

      ${filtered.length === 0
        ? q !== ''
          ? html`
              <div
                data-testid="incidents-empty-filter"
                style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}
              >
                <p className="ap-muted" role="status" style=${{ margin: 0 }}>검색 조건에 맞는 장애 이력이 없습니다.</p>
                <button
                  type="button"
                  className="btn-ghost btn-compact"
                  data-testid="incidents-filter-clear"
                  onClick=${handleClearFilter}
                >
                  검색어 지우기
                </button>
              </div>
            `
          : html`<p className="ap-muted">기록된 장애 이력이 없습니다.</p>`
        : html`
            <ul ref=${listRef} className="ap-qpeek-list">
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
                        data-incident-dismiss=${item.id}
                        onClick=${() => handleDismiss(item.id)}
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
