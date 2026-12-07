/**
 * Host disk capacity and runtime store observations.
 *
 * - Decodes `host_storage` / `disk_observation` (filesystem probe + ENOSPC observations)
 * - Threshold-colored capacity bar: ok (<80%), warn (80-90% or status=warning),
 *   bad (>=90% or status=degraded|error or ENOSPC > 0)
 * - Shows complete, partial, missing, and unavailable runtime store observations.
 */

import { html } from '../../lib/html'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { graphql } from 'relay-runtime'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { fetchRelayQuery, RelayTransportError } from '../../core/relay-environment'
import type {
  HostStorageCardRuntimeObservablesQuery,
  HostStorageCardRuntimeObservablesQuery$data,
} from '../../__generated__/HostStorageCardRuntimeObservablesQuery.graphql'
import {
  classifyDiskPressure,
  decodeDiskObservation,
  isEnospcExhausted,
  type HostDiskFilesystem,
  type HostDiskObservation,
} from '../../shell/shell-state'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { diskReasonCodes, diskReasonText, pressureBadgeLabel, pressureTone } from './disk-warning'
import { formatUnixTs, type WorkspaceInspectPayload } from './types'
import './infra.css'

export interface HostStorageCardProps {
  readonly hostStorage: Record<string, unknown> | null
  readonly onInspect?: (payload: WorkspaceInspectPayload) => void
  readonly fetchObservables?: boolean
}

type PartialReason = 'depth_limit' | 'entry_limit' | 'scan_read_failed'
type UnavailableReason = 'not_a_directory' | 'root_read_failed'

interface StoreObservation {
  readonly store: string
  readonly observed_at: number
}

export type RuntimeObservablesStoreEntry = StoreObservation & (
  | { readonly status: 'complete'; readonly bytes: number; readonly files: number }
  | { readonly status: 'partial'; readonly observed_bytes: number; readonly observed_files: number; readonly reasons: readonly PartialReason[] }
  | { readonly status: 'missing' }
  | { readonly status: 'unavailable'; readonly reason: UnavailableReason }
)

const hostStorageCardRuntimeObservablesQuery = graphql`
  query HostStorageCardRuntimeObservablesQuery {
    runtimeObservables {
      stores {
        store
        observedAt
        read {
          __typename
          ... on RuntimeStoreComplete {
            bytes
            files
          }
          ... on RuntimeStorePartial {
            observedBytes
            observedFiles
            reasons
          }
          ... on RuntimeStoreMissing {
            missing
          }
          ... on RuntimeStoreUnavailable {
            reason
          }
        }
      }
    }
  }
`

type RelayStoreObservation =
  HostStorageCardRuntimeObservablesQuery$data['runtimeObservables']['stores'][number]

function storeDecodeError(message: string): never {
  throw new RelayTransportError({
    kind: 'decode',
    status: 200,
    code: 'invalid_runtime_observables',
    message: `Invalid runtime observables response: ${message}`,
    retryable: false,
  })
}

function parseUnsignedByteString(value: string, context: string): number {
  if (typeof value !== 'string' || !/^\d+$/.test(value)) {
    storeDecodeError(`${context} must be a non-negative decimal integer string`)
  }
  const parsed = Number(value)
  if (!Number.isSafeInteger(parsed)) {
    storeDecodeError(`${context} exceeds safe integer range`)
  }
  return parsed
}

function requireNonNegativeCount(value: number, context: string): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) {
    storeDecodeError(`${context} must be a non-negative integer`)
  }
  return value
}

function mapPartialReason(
  raw: 'DEPTH_LIMIT' | 'ENTRY_LIMIT' | 'SCAN_READ_FAILED' | '%future added value',
  context: string,
): PartialReason {
  switch (raw) {
    case 'DEPTH_LIMIT':
      return 'depth_limit'
    case 'ENTRY_LIMIT':
      return 'entry_limit'
    case 'SCAN_READ_FAILED':
      return 'scan_read_failed'
    default:
      storeDecodeError(`${context} has unknown partial reason ${JSON.stringify(raw)}`)
  }
}

function mapUnavailableReason(
  raw: 'NOT_A_DIRECTORY' | 'ROOT_READ_FAILED' | '%future added value',
  context: string,
): UnavailableReason {
  switch (raw) {
    case 'NOT_A_DIRECTORY':
      return 'not_a_directory'
    case 'ROOT_READ_FAILED':
      return 'root_read_failed'
    default:
      storeDecodeError(`${context} has unknown unavailable reason ${JSON.stringify(raw)}`)
  }
}

export function mapRelayRuntimeObservablesStores(
  stores: readonly RelayStoreObservation[],
): RuntimeObservablesStoreEntry[] {
  return stores.map((entry, index) => {
    const context = `stores[${index}]`
    if (typeof entry.store !== 'string' || entry.store.length === 0) {
      storeDecodeError(`${context}.store must be a non-empty string`)
    }
    if (typeof entry.observedAt !== 'number' || !Number.isFinite(entry.observedAt)) {
      storeDecodeError(`${context}.observedAt must be a finite number`)
    }
    const base = { store: entry.store, observed_at: entry.observedAt }
    const read = entry.read
    switch (read.__typename) {
      case 'RuntimeStoreComplete':
        return {
          ...base,
          status: 'complete',
          bytes: parseUnsignedByteString(read.bytes, `${context}.read.bytes`),
          files: requireNonNegativeCount(read.files, `${context}.read.files`),
        }
      case 'RuntimeStorePartial': {
        if (read.reasons.length === 0) {
          storeDecodeError(`${context}.read.reasons must be non-empty`)
        }
        return {
          ...base,
          status: 'partial',
          observed_bytes: parseUnsignedByteString(read.observedBytes, `${context}.read.observedBytes`),
          observed_files: requireNonNegativeCount(read.observedFiles, `${context}.read.observedFiles`),
          reasons: read.reasons.map((reason, reasonIndex) =>
            mapPartialReason(reason, `${context}.read.reasons[${reasonIndex}]`),
          ),
        }
      }
      case 'RuntimeStoreMissing':
        return { ...base, status: 'missing' }
      case 'RuntimeStoreUnavailable':
        return {
          ...base,
          status: 'unavailable',
          reason: mapUnavailableReason(read.reason, `${context}.read.reason`),
        }
      default:
        storeDecodeError(`${context}.read has unknown typename ${JSON.stringify(read.__typename)}`)
    }
  })
}

const GIB = 1024 * 1024 * 1024
const MIB = 1024 * 1024
const KIB = 1024

export function formatBinaryBytes(bytes: number | null | undefined): string {
  if (typeof bytes !== 'number' || !Number.isFinite(bytes) || bytes < 0) return '미보고'
  if (bytes >= GIB) return `${(bytes / GIB).toFixed(1)} GiB`
  if (bytes >= MIB) return `${(bytes / MIB).toFixed(1)} MiB`
  if (bytes >= KIB) return `${(bytes / KIB).toFixed(1)} KiB`
  return `${Math.round(bytes)} B`
}

export function formatGiB(bytes: number | null | undefined): string {
  if (typeof bytes !== 'number' || !Number.isFinite(bytes) || bytes < 0) return '미보고'
  return `${(bytes / GIB).toFixed(1)} GiB`
}

/** Where the disk is mounted and which path was measured, for the capacity
 *  block's tooltip: paths stay off the card itself. */
function filesystemTitle(fs: HostDiskFilesystem, mascRoot: string | null): string | undefined {
  const path = fs.path ?? mascRoot
  const lines = [
    ...(fs.mountedOn !== null ? [`마운트: ${fs.mountedOn}`] : []),
    ...(fs.filesystem !== null ? [`파일시스템: ${fs.filesystem}`] : []),
    ...(path !== null ? [`경로: ${path}`] : []),
  ]
  return lines.length > 0 ? lines.join('\n') : undefined
}

type StoresLoadState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'ready'; readonly stores: readonly RuntimeObservablesStoreEntry[] }
  | { readonly kind: 'unavailable'; readonly reason: string }

function measuredBytes(entry: RuntimeObservablesStoreEntry): number | null {
  switch (entry.status) {
    case 'complete': return entry.bytes
    case 'partial': return entry.observed_bytes
    case 'missing':
    case 'unavailable': return null
  }
}

const partialReasonLabels = {
  depth_limit: '탐색 깊이 제한',
  entry_limit: '탐색 항목 제한',
  scan_read_failed: '일부 경로 읽기 실패',
}

const unavailableReasonLabels = {
  not_a_directory: '저장소 경로가 디렉터리가 아님',
  root_read_failed: '저장소 경로 읽기 실패',
}

function storeSize(entry: RuntimeObservablesStoreEntry): string {
  switch (entry.status) {
    case 'complete': return formatBinaryBytes(entry.bytes)
    case 'partial': return `부분 집계 · ${formatBinaryBytes(entry.observed_bytes)}`
    case 'missing': return '경로 없음'
    case 'unavailable': return unavailableReasonLabels[entry.reason]
  }
}

function completeStoreTotal(stores: readonly RuntimeObservablesStoreEntry[]): number | null {
  let total: number | null = null
  for (const store of stores) {
    switch (store.status) {
      case 'complete': total = (total ?? 0) + store.bytes; break
      case 'missing': break
      case 'partial':
      case 'unavailable': return null
    }
  }
  return total
}

export function HostStorageCard(props: HostStorageCardProps) {
  const { hostStorage, onInspect, fetchObservables = true } = props
  const epoch = sessionEpoch.value
  const decoded: HostDiskObservation | null = useMemo(
    () => decodeDiskObservation(hostStorage),
    [hostStorage],
  )
  const pressure = useMemo(() => classifyDiskPressure(decoded), [decoded])
  const hasStructuredFs = decoded?.filesystem != null
  const tone = pressureTone(pressure.level, decoded !== null)

  const [rawOpen, setRawOpen] = useState(false)
  const [storesOpenPref, setStoresOpenPref] = useState<boolean | null>(null)
  const [storesState, setStoresState] = useState<StoresLoadState>({ kind: 'idle' })
  const abortRef = useRef<AbortController | null>(null)

  const loadStores = useCallback(async () => {
    if (!fetchObservables) return
    abortRef.current?.abort()
    const ctrl = new AbortController()
    abortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setStoresState({ kind: 'loading' })
    const res = await fetchRelayQuery<HostStorageCardRuntimeObservablesQuery>(
      hostStorageCardRuntimeObservablesQuery,
      {},
      { signal: ctrl.signal },
    )
    if (ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setStoresState({ kind: 'unavailable', reason: res.error.message })
      return
    }
    let parsed: RuntimeObservablesStoreEntry[]
    try {
      parsed = mapRelayRuntimeObservablesStores(res.value.runtimeObservables.stores)
    } catch (error) {
      setStoresState({
        kind: 'unavailable',
        reason: error instanceof Error ? error.message : 'runtime-observables 미보고',
      })
      return
    }
    const sorted = parsed.sort((a, b) => (measuredBytes(b) ?? -1) - (measuredBytes(a) ?? -1))
    setStoresState({ kind: 'ready', stores: sorted })
  }, [fetchObservables])

  useEffect(() => {
    if (!fetchObservables) return
    void loadStores()
    return () => {
      abortRef.current?.abort()
      abortRef.current = null
    }
  }, [epoch, fetchObservables, loadStores])

  const fs = decoded?.filesystem ?? null
  const capacityPct = fs?.capacityPercent ?? null
  const clampedPct = capacityPct !== null ? Math.max(0, Math.min(100, capacityPct)) : null
  const exhaustionTotal = decoded?.exhaustionTotal ?? 0
  const recentEnospc = isEnospcExhausted(decoded)

  const storesList = storesState.kind === 'ready' ? storesState.stores : []
  const totalStoreBytes = completeStoreTotal(storesList)
  const hasIncompleteStores = storesList.some((entry) => entry.status === 'partial' || entry.status === 'unavailable')
  const storesSummary = totalStoreBytes !== null
    ? `${formatBinaryBytes(totalStoreBytes)} · ${storesList.length}개 스토어`
    : hasIncompleteStores
      ? `전체 크기 미확인 · ${storesList.length}개 스토어`
      : storesList.length === 0 ? '관측 대기' : '관측한 저장소 경로 없음'
  const storesExpanded = storesOpenPref ?? (storesList.length > 0 && storesList.length <= 5)

  return html`
    <section className="hst-card" data-testid="sandbox-host-storage" aria-label="호스트 스토리지">
      <div className="hst-head">
        <div className="hst-head-title">
          <h3>호스트 스토리지</h3>
          <span className="hst-badge" data-tone=${tone} data-testid="host-storage-status-badge">
            ${pressureBadgeLabel(pressure.level, decoded !== null)}
          </span>
        </div>
        <div className="hst-head-actions">
          ${fetchObservables && html`
            <button
              type="button"
              className="btn-ghost hst-btn-sm"
              disabled=${storesState.kind === 'loading'}
              onClick=${() => void loadStores()}
            >
              저장소 새로고침
            </button>
          `}
          ${onInspect && html`
            <button
              type="button"
              className="btn-ghost hst-btn-sm"
              onClick=${() => onInspect({
                title: 'Host Storage',
                kind: 'host_storage',
                data: hostStorage,
                render: () => html`
                  <${StructuredPayloadView}
                    value=${hostStorage}
                    defaultCollapsed=${false}
                    emptyText="없음"
                    testId="host-storage-inspect"
                  />
                `,
              })}
            >
              [⤢] 원본
            </button>
          `}
        </div>
      </div>

      ${exhaustionTotal > 0 && recentEnospc && html`
        <div className="hst-enospc-alert" role="alert" data-testid="host-storage-enospc-alert">
          <strong>ENOSPC 공간 부족 관측 (<span className="tnum">${exhaustionTotal}</span>건)</strong>
          ${decoded?.lastExhaustionTs != null && html`
            <span className="mono"> · 마지막 관측: ${formatUnixTs(decoded.lastExhaustionTs)}</span>
          `}
        </div>
      `}

      ${exhaustionTotal > 0 && !recentEnospc && html`
        <div className="hst-reasons" role="note" data-testid="host-storage-enospc-history">
          과거 ENOSPC 관측 이력 (<span className="tnum">${exhaustionTotal}</span>건)
          ${decoded?.lastExhaustionTs != null && html`
            <span className="mono"> · 마지막 관측: ${formatUnixTs(decoded.lastExhaustionTs)}</span>
          `}
        </div>
      `}

      ${decoded && decoded.statusReasons.length > 0 && html`
        <div className="hst-reasons" role="status" data-testid="host-storage-reasons" title=${diskReasonCodes(decoded.statusReasons)}>
          ${decoded.statusReasons.map(diskReasonText).join(' · ')}
        </div>
      `}

      ${fs?.error
        ? html`
            <div className="hst-fs-error" role="status" data-testid="host-storage-fs-error">
              파일시스템 프로브 오류: <span className="mono">${fs.error}</span>
            </div>
          `
        : hasStructuredFs && fs
          ? html`
              <div
                className="hst-capacity-block"
                data-testid="host-storage-capacity"
                title=${filesystemTitle(fs, decoded?.mascRoot ?? null)}
              >
                <div className="hst-capacity-top">
                  <span className="hst-capacity-primary tnum">
                    ${formatGiB(fs.availableBytes)} 사용 가능 / ${formatGiB(fs.totalBytes)} 전체
                  </span>
                  <span className="hst-capacity-pct tnum" data-tone=${tone}>
                    사용률 ${capacityPct !== null ? `${capacityPct.toFixed(1)}%` : '미보고'}
                  </span>
                </div>
                <div
                  className="hst-bar-track"
                  role="progressbar"
                  aria-label="호스트 디스크 사용률"
                  aria-valuemin=${0}
                  aria-valuemax=${100}
                  aria-valuenow=${clampedPct !== null ? Math.round(clampedPct) : 0}
                >
                  <div
                    className="hst-bar-fill"
                    data-tone=${tone}
                    style=${{ width: `${clampedPct ?? 0}%` }}
                  />
                </div>
              </div>
            `
          : html`
              <div className="hst-empty">
                ${hostStorage ? '파일시스템 측정값 미보고' : '호스트 스토리지 정보 미보고'}
              </div>
            `}

      <!-- Runtime store observations -->
      ${fetchObservables && html`
        <div className="hst-stores" data-testid="host-storage-masc-stores">
          <button
            type="button"
            className="ap-disclosure-trigger hst-stores-trigger"
            data-testid="host-storage-stores-toggle"
            aria-expanded=${storesExpanded}
            onClick=${() => setStoresOpenPref(!storesExpanded)}
          >
            <span className="hst-stores-summary">
              <span>런타임 저장소 관측</span>
              <span className="mono tnum hst-meta">
                ${storesState.kind === 'loading'
                  ? '불러오는 중…'
                  : storesState.kind === 'ready'
                    ? storesSummary
                    : storesState.kind === 'unavailable'
                      ? storesState.reason
                      : '대기 중'}
              </span>
            </span>
            <span aria-hidden="true">${storesExpanded ? '▾' : '▸'}</span>
          </button>

          ${storesExpanded && html`
            <div className="hst-stores-body" data-testid="host-storage-stores-body">
              ${storesState.kind === 'ready' && storesList.length > 0
                ? html`
                    <table className="hst-store-table">
                      <thead>
                        <tr>
                          <th>스토어</th>
                          <th className="hst-num">크기</th>
                          <th className="hst-num">파일</th>
                          <th>비중</th>
                          <th>관측 시각</th>
                        </tr>
                      </thead>
                      <tbody>
                        ${storesList.map((entry) => {
                          const share = entry.status === 'complete' && totalStoreBytes !== null && totalStoreBytes > 0
                            ? (entry.bytes / totalStoreBytes) * 100
                            : null
                          const files = entry.status === 'complete'
                            ? entry.files
                            : entry.status === 'partial' ? entry.observed_files : null
                          return html`
                            <tr key=${entry.store}>
                              <td className="mono hst-store-name" title=${entry.store}>${entry.store}</td>
                              <td className="mono tnum hst-num">
                                ${storeSize(entry)}
                                ${entry.status === 'partial' && html`
                                  <div className="hst-meta">${entry.reasons.map((reason) => partialReasonLabels[reason]).join(' · ')}</div>
                                `}
                              </td>
                              <td className="mono tnum hst-num">${files !== null ? files.toLocaleString() : '—'}</td>
                              <td className="hst-store-bar-cell">
                                ${share === null ? '—' : html`
                                  <div className="hst-store-bar-track">
                                    <div className="hst-store-bar-fill" style=${{ width: `${share.toFixed(1)}%` }} />
                                  </div>
                                  <span className="mono tnum hst-store-share">${share.toFixed(0)}%</span>
                                `}
                              </td>
                              <td className="mono tnum">${formatUnixTs(entry.observed_at)}</td>
                            </tr>
                          `
                        })}
                      </tbody>
                    </table>
                  `
                : html`
                    <div className="hst-empty">
                      ${storesState.kind === 'loading'
                        ? '런타임 스토어 통계 수집 중…'
                        : storesState.kind === 'unavailable'
                          ? `스토어 통계를 불러오지 못했습니다 (${storesState.reason})`
                          : '관측 대기'}
                    </div>
                  `}
            </div>
          `}
        </div>
      `}

      <!-- Default-collapsed Raw JSON Disclosure -->
      <div className="ap-disclosure hst-raw-disclosure">
        <button
          type="button"
          className="ap-disclosure-trigger"
          data-testid="sandbox-host-storage-toggle"
          aria-expanded=${rawOpen}
          onClick=${() => setRawOpen((v) => !v)}
        >
          <span className="hst-raw-summary">원시 JSON</span>
          <span aria-hidden="true">${rawOpen ? '▾' : '▸'}</span>
        </button>
        ${rawOpen && html`
          <div className="ap-disclosure-body" data-testid="sandbox-host-storage-body">
            <${StructuredPayloadView}
              value=${hostStorage}
              defaultCollapsed=${false}
              defaultMode="raw"
              emptyText="없음"
              testId="host-storage-raw-payload"
            />
          </div>
        `}
      </div>
    </section>
  `
}
