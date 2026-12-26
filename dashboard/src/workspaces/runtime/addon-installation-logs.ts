/**
 * Lanes → Add-ons: per-module `로그` card.
 *
 * One installation's rows from yesterday's and today's daily system log files
 * (`Query.dashboardLogs(installation:)`), the read the Logs tab's installation
 * box makes. The card is a collapsed `<details>` that reads each time it is
 * opened (0 mount fetches) and again on `새로고침`; the rows of the last read
 * stay on screen while the next read runs. Each run keeps the server's order.
 */

import { html } from '../../lib/html'
import { useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { currentSessionEpoch, isEpochCurrent } from '../../core'
import { INSTALLATION_LOGS_LIMIT } from '../infra/logs-installation'
import { readLogsSnapshot, type LogsSnapshot } from '../infra/logs-read'
import { formatUnixTs, type TimelineEntry } from '../infra/types'
import { InstallationLogNotice, levelColor } from '../infra/logs-tab'
import './addon-installation-logs.css'

const filters = [
  { id: 'all', label: '전체' },
  { id: 'stderr', label: '워커 출력' },
  { id: 'action', label: '명령 결과' },
  { id: 'warning', label: '경고·오류' },
] as const
type Filter = typeof filters[number]['id']

// Only host-supplied fields identify the origin. A worker can print any text.
function origin(entry: TimelineEntry) {
  if (entry.module !== 'LaneAddon') return null
  if (entry.details.stream === 'stderr') return 'stderr'
  if (entry.details.event === 'action') return 'action'
  return null
}

function matches(entry: TimelineEntry, filter: Filter): boolean {
  switch (filter) {
    case 'all': return true
    case 'warning': return entry.level === 'WARN' || entry.level === 'ERROR'
    case 'action':
    case 'stderr': return origin(entry) === filter
  }
}

// Reserve the selected run even when the window only contains other workers.
// A declaration change without an instance ID belongs to the installation.
function byRun(entries: readonly TimelineEntry[], selected: string | null) {
  const groups = new Map<string | null, TimelineEntry[]>()
  if (selected !== null) groups.set(selected, [])
  for (const entry of entries) {
    const instance = entry.details.instance_id
    const id = typeof instance === 'string' && instance.trim() !== '' ? instance : null
    const group = groups.get(id)
    if (group === undefined) groups.set(id, [entry])
    else group.push(entry)
  }
  return Array.from(groups)
}

function logRow(entry: TimelineEntry) {
  const source = origin(entry)
  const dropped = source === 'stderr' ? entry.details.dropped_bytes : null
  return html`
    <li key=${entry.id + '/' + entry.tsUnix}>
      <div className="la-log-meta">
        <span className="tnum">${formatUnixTs(entry.tsUnix)}</span>
        <span style=${{ color: levelColor(entry.level) }}>${entry.level}</span>
        <span>${source === 'stderr' ? '워커 출력' : source === 'action' ? '명령 결과' : entry.module}</span>
        ${typeof dropped === 'number' && Number.isSafeInteger(dropped) && dropped > 0 &&
          html`<span className="la-log-cut">끝 ${dropped}바이트 생략</span>`}
      </div>
      <bdi>${entry.message}</bdi>
    </li>`
}

function LogRows({ entries, selected }: {
  readonly entries: readonly TimelineEntry[]
  readonly selected: string | null
}) {
  const [filter, select] = useState<Filter>('all')
  const shown = entries.filter(entry => matches(entry, filter))
  return html`
    <div role="group" aria-label="설치 로그 필터" className="la-log-filters">
      ${filters.map(({ id, label }) => html`
        <button key=${id} type="button" className="btn-ghost" aria-pressed=${filter === id}
          onClick=${() => select(id)}>${label}</button>
      `)}
      <span role="status">${shown.length} / ${entries.length}</span>
    </div>
    ${!shown.length ? html`<p>불러온 로그에 이 조건과 맞는 항목이 없습니다.</p>` : html`
      <div data-testid="addon-installation-logs-rows" className="la-log-rows mono" key=${JSON.stringify([filter, selected])}>
        ${byRun(shown, selected).map(([id, rows], index) => {
          const chosen = id !== null && id === selected
          return html`
            <details key=${JSON.stringify(id)} data-instance-id=${id} className="la-log-run"
              open=${chosen || id === null || (selected === null && index === 0)}>
              <summary>
                ${chosen ? '선택한 실행' : id === null ? '실행 ID 없음' : '실행'}
                ${id !== null && html`<bdi>${id}</bdi>`} · ${rows.length}건
              </summary>
              ${rows.length
                ? html`<ol>${rows.map(logRow)}</ol>`
                : html`<p>표시 중인 기록에 이 실행은 없습니다.</p>`}
            </details>`
        })}
      </div>
    `}
  `
}

type LoadState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'loading' }
  | ({ readonly kind: 'loaded' } & LogsSnapshot)
  | { readonly kind: 'failed'; readonly message: string }

export interface AddonInstallationLogsProps {
  readonly installationId: string
  readonly manual?: boolean
  readonly selectedInstanceId?: string | null
}

export function AddonInstallationLogs({ installationId, manual, selectedInstanceId = null }: AddonInstallationLogsProps) {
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
    setState({ kind: 'loaded', ...res.value })
  }

  const handleToggle = (event: SyntheticEvent) => {
    if (event.target !== event.currentTarget) return
    const nextOpen = (event.currentTarget as HTMLDetailsElement).open
    setOpen(nextOpen)
    if (nextOpen) void load()
  }

  const count = state.kind === 'loaded' ? ` (${state.entries.length})` : ''

  return html`
    <details className="wka-card" data-testid="addon-installation-logs" open=${open} onToggle=${handleToggle}>
      <summary style=${{ cursor: 'pointer', fontWeight: 600, fontSize: 'var(--fs-13)' }}>
        로그${count} · ${manual ? '실행 ID' : '설치 ID'} <bdi className="mono" style=${{ fontWeight: 400, color: 'var(--fg-2)' }}>${installationId}</bdi>
      </summary>
      ${open && html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', marginTop: 'var(--sp-2)' }}>
          <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
            <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
              어제와 오늘의 최근 ${INSTALLATION_LOGS_LIMIT}건까지 실행별로 묶어 최신순으로 표시합니다.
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
          ${state.kind === 'loaded' && html`
            <${InstallationLogNotice} unreadableRows=${state.unreadableRows} />
            ${state.entries.length === 0 && state.unreadableRows === 0 && html`
              <div data-testid="addon-installation-logs-empty" style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-3)' }}>
                어제와 오늘 이 ID로 기록한 로그가 없습니다.
              </div>
            `}
            ${state.entries.length > 0 && html`<${LogRows} entries=${state.entries} selected=${selectedInstanceId} />`}
          `}
        </div>
      `}
    </details>
  `
}
