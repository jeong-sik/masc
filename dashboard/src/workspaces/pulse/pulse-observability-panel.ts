/**
 * On-demand Bridged Server Observability Diagnostics disclosure for `1 Pulse`.
 *
 * - Collapsed by default: emits 0 HTTP requests on initial Pulse mount.
 * - On expand (or explicit refresh), queries the 5 bridged read-only observability
 *   endpoints (`dashboard/bootstrap`, `dashboard/execution-trust`,
 *   `dashboard/execution/publication`, `dashboard/telemetry/summary`,
 *   `dashboard/telemetry?n=20`) — live on authenticated workspace servers
 *   (`0x 404` / `0x 403`).
 * - Isolates per-source failures via `Promise.allSettled` and fences responses
 *   with `sessionEpoch` + `AbortController`.
 */

import { html } from '../../lib/html'
import { useCallback, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import {
  fetchDashboardExecutionPublication,
  fetchDashboardExecutionTrust,
  type DashboardExecutionTrustResponse,
} from '../../api/dashboard-execution'
import { fetchDashboardBootstrap } from '../../api/dashboard-hot'
import {
  fetchTelemetry,
  fetchTelemetrySummary,
  type TelemetryResponse,
  type TelemetrySummaryResponse,
} from '../../api/dashboard-telemetry'
import { RefreshButton } from '../../components/primitives/refresh-button'
import type { DashboardBootstrapResponse, DashboardExecutionResponse } from '../../types'
import type { WorkspaceInspectPayload } from '../types'

interface SourceSlot<T> {
  readonly kind: 'idle' | 'loading' | 'ready' | 'failed'
  readonly data?: T
  readonly error?: string
}

interface ObservabilitySnapshot {
  readonly bootstrap: SourceSlot<DashboardBootstrapResponse>
  readonly trust: SourceSlot<DashboardExecutionTrustResponse>
  readonly publication: SourceSlot<DashboardExecutionResponse>
  readonly telemetrySummary: SourceSlot<TelemetrySummaryResponse>
  readonly telemetryFeed: SourceSlot<TelemetryResponse>
}

const INITIAL_SNAPSHOT: ObservabilitySnapshot = {
  bootstrap: { kind: 'idle' },
  trust: { kind: 'idle' },
  publication: { kind: 'idle' },
  telemetrySummary: { kind: 'idle' },
  telemetryFeed: { kind: 'idle' },
}

function settledToSlot<T>(res: PromiseSettledResult<T>): SourceSlot<T> {
  if (res.status === 'fulfilled') return { kind: 'ready', data: res.value }
  const msg = res.reason instanceof Error ? res.reason.message : String(res.reason)
  return { kind: 'failed', error: msg }
}

function slotSummaryText<T>(slot: SourceSlot<T>, formatReady: (data: T) => string): string {
  switch (slot.kind) {
    case 'idle': return '대기 중'
    case 'loading': return '불러오는 중…'
    case 'failed': return `조회 실패: ${slot.error ?? '알 수 없는 오류'}`
    case 'ready': return slot.data !== undefined ? formatReady(slot.data) : '—'
  }
}

export interface PulseObservabilityPanelProps {
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
}

export function PulseObservabilityPanel(props: PulseObservabilityPanelProps) {
  const epoch = sessionEpoch.value
  const [open, setOpen] = useState(false)
  const [snapshot, setSnapshot] = useState<ObservabilitySnapshot>(INITIAL_SNAPSHOT)
  const abortRef = useRef<AbortController | null>(null)

  const loadAll = useCallback(async () => {
    abortRef.current?.abort()
    const controller = new AbortController()
    abortRef.current = controller
    const signal = controller.signal

    setSnapshot({
      bootstrap: { kind: 'loading' },
      trust: { kind: 'loading' },
      publication: { kind: 'loading' },
      telemetrySummary: { kind: 'loading' },
      telemetryFeed: { kind: 'loading' },
    })

    const [bootstrap, trust, publication, telemetrySummary, telemetryFeed] =
      await Promise.allSettled([
        fetchDashboardBootstrap({ signal }),
        fetchDashboardExecutionTrust({ signal }),
        fetchDashboardExecutionPublication({ signal }),
        fetchTelemetrySummary({ signal }),
        fetchTelemetry({ n: 20, signal }),
      ])

    if (signal.aborted || !isEpochCurrent(epoch)) return
    setSnapshot({
      bootstrap: settledToSlot(bootstrap),
      trust: settledToSlot(trust),
      publication: settledToSlot(publication),
      telemetrySummary: settledToSlot(telemetrySummary),
      telemetryFeed: settledToSlot(telemetryFeed),
    })
  }, [epoch])

  useEffect(() => {
    abortRef.current?.abort()
    abortRef.current = null
    setSnapshot(INITIAL_SNAPSHOT)
    if (open) {
      void loadAll()
    }
    return () => {
      abortRef.current?.abort()
    }
  }, [epoch, open, loadAll])

  const hasAnyError = [
    snapshot.bootstrap,
    snapshot.trust,
    snapshot.publication,
    snapshot.telemetrySummary,
    snapshot.telemetryFeed,
  ].some((s) => s.kind === 'failed')

  const isLoading = snapshot.bootstrap.kind === 'loading'
    || snapshot.trust.kind === 'loading'
    || snapshot.publication.kind === 'loading'
    || snapshot.telemetrySummary.kind === 'loading'
    || snapshot.telemetryFeed.kind === 'loading'

  return html`
    <details
      className="ap-disclosure pulse-candle-disclosure"
      data-testid="pulse-observability-disclosure"
      aria-label="서버 관측 진단 (Bootstrap · Trust · Telemetry)"
      open=${open || undefined}
      onToggle=${(e: SyntheticEvent) => {
        const nextOpen = (e.currentTarget as HTMLDetailsElement).open
        setOpen(nextOpen)
      }}
    >
      <summary className="ap-disclosure-trigger">
        <span>서버 관측 진단</span>
        <span aria-hidden="true">${open ? '▾' : '▸'}</span>
      </summary>
      <div className="ap-disclosure-body">
        ${open && html`
          <div className="pulse-card-head">
            ${isLoading || hasAnyError
              ? html`
                  <span className="pulse-empty">
                    ${isLoading
                      ? '관측 스냅샷 불러오는 중…'
                      : '일부 관측 소스 조회에 실패했습니다'}
                  </span>
                `
              : html`<span aria-hidden="true"></span>`}
            <${RefreshButton} onRefresh=${() => void loadAll()} />
          </div>
          <div className="pulse-kv-grid" data-testid="pulse-observability-grid">
            <div className="pulse-kv">
              <span className="pulse-kv-k">Bootstrap</span>
              <span className="pulse-kv-v" data-testid="obs-bootstrap-value">
                ${slotSummaryText(snapshot.bootstrap, (b) => {
                  const rec = b as unknown as Record<string, unknown>
                  const status = typeof rec.status === 'string' ? rec.status : 'ok'
                  const agents = Array.isArray(rec.agents) ? rec.agents.length : null
                  return agents !== null ? `${status} · agents ${agents}` : status
                })}
              </span>
            </div>
            <div className="pulse-kv">
              <span className="pulse-kv-k">Execution Trust</span>
              <span className="pulse-kv-v" data-testid="obs-trust-value">
                ${slotSummaryText(snapshot.trust, (t) => `${t.keepers.length} / ${t.total} keepers`)}
              </span>
            </div>
            <div className="pulse-kv">
              <span className="pulse-kv-k">Execution Publication</span>
              <span className="pulse-kv-v" data-testid="obs-publication-value">
                ${slotSummaryText(snapshot.publication, (p) => {
                  const rec = p as unknown as Record<string, unknown>
                  const gen = typeof rec.generated_at === 'string' ? rec.generated_at : null
                  return gen ? `published · ${gen}` : 'available'
                })}
              </span>
            </div>
            <div className="pulse-kv">
              <span className="pulse-kv-k">Telemetry Summary</span>
              <span className="pulse-kv-v" data-testid="obs-telemetry-summary-value">
                ${slotSummaryText(snapshot.telemetrySummary, (s) => `${s.sources.length} sources · ${s.total_entries} entries`)}
              </span>
            </div>
            <div className="pulse-kv">
              <span className="pulse-kv-k">Telemetry Recent</span>
              <span className="pulse-kv-v" data-testid="obs-telemetry-feed-value">
                ${slotSummaryText(snapshot.telemetryFeed, (f) => `${f.entries.length} / ${f.count} rows`)}
              </span>
            </div>
          </div>
          <div className="pulse-card-head">
            <button
              type="button"
              className="btn-ghost"
              data-testid="obs-inspect-btn"
              disabled=${isLoading}
              onClick=${() => props.onInspect({
                title: 'Server Observability Diagnostics',
                subtitle: 'bootstrap · execution-trust · publication · telemetry',
                kind: 'observability',
                data: {
                  bootstrap: snapshot.bootstrap,
                  execution_trust: snapshot.trust,
                  execution_publication: snapshot.publication,
                  telemetry_summary: snapshot.telemetrySummary,
                  telemetry_recent: snapshot.telemetryFeed,
                },
              })}
            >
              원본 관측 JSON 검사
            </button>
          </div>
        `}
      </div>
    </details>
  `
}
