/**
 * Lanes → Add-ons: per-module `로그` card.
 *
 * One installation's rows from yesterday's and today's daily system log files
 * (`Query.dashboardLogs(installation:)`), the read the Logs tab's installation
 * box makes. The card is a collapsed `<details>` that reads each time it is
 * opened (0 mount fetches) and again on `새로고침`; the rows of the last read
 * stay on screen while the next read runs. Rows come newest first, as the
 * server sends them.
 */

import { html } from '../../lib/html'
import { useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { currentSessionEpoch, isEpochCurrent } from '../../core'
import { INSTALLATION_LOGS_LIMIT } from '../infra/logs-installation'
import { readLogsSnapshot } from '../infra/logs-read'
import { formatUnixTs, type TimelineEntry, type TimelineLevel } from '../infra/types'

type LoadState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'loaded'; readonly entries: readonly TimelineEntry[] }
  | { readonly kind: 'failed'; readonly message: string }

function levelColor(level: TimelineLevel): string {
  switch (level) {
    case 'ERROR': return 'var(--err-fg)'
    case 'WARN': return 'var(--warn-fg)'
    case 'INFO': return 'var(--info-fg)'
    case 'DEBUG': return 'var(--fg-3)'
  }
}

export interface AddonInstallationLogsProps {
  readonly installationId: string
}

export function AddonInstallationLogs({ installationId }: AddonInstallationLogsProps) {
  const [open, setOpen] = useState(false)
  const [state, setState] = useState<LoadState>({ kind: 'idle' })
  const [refreshing, setRefreshing] = useState(false)
  const mountedRef = useRef(true)
  const abortRef = useRef<AbortController | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      abortRef.current?.abort()
    }
  }, [])

  const load = async () => {
    abortRef.current?.abort()
    const ctrl = new AbortController()
    abortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setRefreshing(true)
    setState((prev) => (prev.kind === 'loaded' ? prev : { kind: 'loading' }))
    const res = await readLogsSnapshot(
      { limit: INSTALLATION_LOGS_LIMIT, installation: installationId },
      { signal: ctrl.signal },
    )
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || ctrl.signal.aborted) return
    setRefreshing(false)
    if (!res.ok) {
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
      setState({ kind: 'failed', message: res.error.message })
      return
    }
    setState({ kind: 'loaded', entries: res.value })
  }

  const handleToggle = (event: SyntheticEvent) => {
    const nextOpen = (event.currentTarget as HTMLDetailsElement).open
    setOpen(nextOpen)
    if (nextOpen) void load()
  }

  const count = state.kind === 'loaded' ? ` (${state.entries.length})` : ''

  return html`
    <details className="wka-card" data-testid="addon-installation-logs" open=${open} onToggle=${handleToggle}>
      <summary style=${{ cursor: 'pointer', fontWeight: 600, fontSize: 'var(--fs-13)' }}>
        로그${count} · <span className="mono" style=${{ fontWeight: 400, color: 'var(--fg-2)' }}>${installationId}</span>
      </summary>
      ${open && html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', marginTop: 'var(--sp-2)' }}>
          <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
            <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
              어제·오늘 로그 파일에서 이 설치 이름이 붙은 줄, 최근 ${INSTALLATION_LOGS_LIMIT}줄까지 (워커 출력 포함)
            </span>
            <button type="button" className="btn-ghost" data-testid="addon-installation-logs-refresh"
              disabled=${refreshing} onClick=${() => void load()}>
              ${refreshing ? '불러오는 중…' : '새로고침'}
            </button>
          </div>
          ${state.kind === 'loading' && html`<span role="status"><${InlineSpinner} /> 로그 읽는 중…</span>`}
          ${state.kind === 'failed' && html`
            <div className="ap-error" role="alert" data-testid="addon-installation-logs-error">로그 조회 실패: ${state.message}</div>
          `}
          ${state.kind === 'loaded' && (state.entries.length === 0
            ? html`
              <div data-testid="addon-installation-logs-empty" style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-3)' }}>
                어제·오늘 로그에 이 설치의 줄이 없습니다.
              </div>
            `
            : html`
              <ol data-testid="addon-installation-logs-rows"
                style=${{ margin: 0, padding: 0, listStyle: 'none', display: 'grid', gap: 'var(--sp-1)', maxHeight: '320px', overflowY: 'auto' }}>
                ${state.entries.map((entry) => html`
                  <li key=${entry.id} className="mono" style=${{ fontSize: 'var(--fs-12)', display: 'flex', gap: 'var(--sp-2)', alignItems: 'baseline' }}>
                    <span className="tnum" style=${{ flex: 'none', whiteSpace: 'nowrap' }}>${formatUnixTs(entry.tsUnix)}</span>
                    <span style=${{ flex: 'none', whiteSpace: 'nowrap', color: levelColor(entry.level) }}>${entry.level}</span>
                    <span style=${{ flex: '1 1 auto', minWidth: 0, overflowWrap: 'anywhere' }}>${entry.message}</span>
                  </li>
                `)}
              </ol>
            `)}
        </div>
      `}
    </details>
  `
}
