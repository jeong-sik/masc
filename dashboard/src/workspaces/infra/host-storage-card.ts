/**
 * Host disk capacity and runtime store observations.
 *
 * - Decodes `host_storage` / `disk_observation` (filesystem probe + ENOSPC observations)
 * - Capacity and severity come from the host's observation.
 * - Renders runtime store observations via strict Relay 21 Client Hooks
 *   (`loadQuery` with `store-only` retention + `usePreloadedQuery` + nested
 *   `useFragment` data masking + `fetchRelayQuery` per-caller deadlines) with
 *   the Relay Store as SSOT.
 */

import { html } from '../../lib/html'
import {
  Component,
  Suspense,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type Ref,
  type ReactNode,
} from 'react'
import {
  RelayEnvironmentProvider,
  loadQuery,
  useFragment,
  usePreloadedQuery,
  type PreloadedQuery,
} from 'react-relay'
import { graphql, type Environment } from 'relay-runtime'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { fetchRelayQuery, getRelayEnvironment, RelayTransportError } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import type { HostStorageCardRuntimeObservablesQuery } from '../../__generated__/HostStorageCardRuntimeObservablesQuery.graphql'
import type {
  HostStorageCardStores_observables$data,
  HostStorageCardStores_observables$key,
} from '../../__generated__/HostStorageCardStores_observables.graphql'
import type {
  HostStorageCardStoreRow_store$data,
  HostStorageCardStoreRow_store$key,
} from '../../__generated__/HostStorageCardStoreRow_store.graphql'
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
  readonly headingRef?: Ref<HTMLHeadingElement>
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
      ...HostStorageCardStores_observables
    }
  }
`

const hostStorageCardStoresFragment = graphql`
  fragment HostStorageCardStores_observables on RuntimeObservablesSnapshot {
    stores {
      store
      read {
        __typename
        ... on RuntimeStoreComplete {
          bytes
        }
        ... on RuntimeStorePartial {
          observedBytes
        }
        ... on RuntimeStoreMissing {
          __typename
        }
        ... on RuntimeStoreUnavailable {
          __typename
        }
      }
      ...HostStorageCardStoreRow_store
    }
  }
`

const hostStorageCardStoreRowFragment = graphql`
  fragment HostStorageCardStoreRow_store on RuntimeStoreObservation {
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
`

type RelayStoreObservation = {
  readonly store: HostStorageCardStoreRow_store$data['store']
  readonly observedAt: HostStorageCardStoreRow_store$data['observedAt']
  readonly read: HostStorageCardStoreRow_store$data['read']
}

type ObservablesOutcome = Result<HostStorageCardRuntimeObservablesQuery['response'], ApiError>

interface PreloadedObservables {
  readonly queryRef: PreloadedQuery<HostStorageCardRuntimeObservablesQuery>
  readonly promise: Promise<ObservablesOutcome>
  readonly outcome: ObservablesOutcome | null
  readonly isDisposed: boolean
  readonly dispose: () => void
}

const preloadedByEnvironment = new WeakMap<Environment, PreloadedObservables>()

function observablesErrorReason(error: ApiError): string {
  return error.message.trim().length > 0 ? error.message : '런타임 관측 지표 미보고'
}

function createPreloadedObservables(
  environment: Environment = getRelayEnvironment(),
  options: { readonly force?: boolean } = {},
): PreloadedObservables {
  const existing = preloadedByEnvironment.get(environment)
  if (!options.force && existing && !existing.isDisposed) {
    return existing
  }
  if (existing) {
    existing.dispose()
  }
  // Retain the query in the Relay store without starting Relay's own network
  // execution; `fetchRelayQuery` owns the per-caller deadline so a shared
  // execution is never aborted when another subscriber expires.
  const queryRef = loadQuery<HostStorageCardRuntimeObservablesQuery>(
    environment,
    hostStorageCardRuntimeObservablesQuery,
    {},
    { fetchPolicy: 'store-only' },
  )
  const abortController = new AbortController()
  let outcome: ObservablesOutcome | null = null
  let disposed = false
  const promise = fetchRelayQuery<HostStorageCardRuntimeObservablesQuery>(
    hostStorageCardRuntimeObservablesQuery,
    {},
    {
      environment,
      signal: abortController.signal,
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    },
  ).then((result) => {
    outcome = result
    return result
  })
  const entry: PreloadedObservables = {
    queryRef,
    promise,
    get outcome() {
      return outcome
    },
    get isDisposed() {
      return disposed || queryRef.isDisposed
    },
    dispose() {
      if (disposed) return
      disposed = true
      if (preloadedByEnvironment.get(environment) === entry) {
        preloadedByEnvironment.delete(environment)
      }
      abortController.abort()
      if (!queryRef.isDisposed) {
        queryRef.dispose()
      }
    },
  }
  preloadedByEnvironment.set(environment, entry)
  return entry
}

/**
 * Starts (or reuses) the Relay preload for runtime store observations on the
 * active epoch's `Environment` with a per-caller deadline. Keyed by
 * `Environment` identity in a `WeakMap` so `sessionEpoch` changes and
 * `resetRelayEnvironmentForTest()` automatically drop stale references.
 */
export function preloadHostStorageObservables(
  environment: Environment = getRelayEnvironment(),
  options: { readonly force?: boolean } = {},
): PreloadedQuery<HostStorageCardRuntimeObservablesQuery> {
  return createPreloadedObservables(environment, options).queryRef
}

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

function mapRelayRuntimeObservablesStore(
  entry: RelayStoreObservation,
  context: string,
): RuntimeObservablesStoreEntry {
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
}

export function mapRelayRuntimeObservablesStores(
  stores: readonly RelayStoreObservation[],
): RuntimeObservablesStoreEntry[] {
  return stores.map((entry, index) => mapRelayRuntimeObservablesStore(entry, `stores[${index}]`))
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

type StoreSummary =
  | { readonly store: string; readonly status: 'complete'; readonly bytes: number }
  | { readonly store: string; readonly status: 'partial'; readonly observed_bytes: number }
  | { readonly store: string; readonly status: 'missing' }
  | { readonly store: string; readonly status: 'unavailable' }

function decodeStoreSummary(
  item: HostStorageCardStores_observables$data['stores'][number],
  context: string,
): StoreSummary {
  if (typeof item.store !== 'string' || item.store.length === 0) {
    storeDecodeError(`${context}.store must be a non-empty string`)
  }
  const read = item.read
  switch (read.__typename) {
    case 'RuntimeStoreComplete':
      return {
        store: item.store,
        status: 'complete',
        bytes: parseUnsignedByteString(read.bytes, `${context}.read.bytes`),
      }
    case 'RuntimeStorePartial':
      return {
        store: item.store,
        status: 'partial',
        observed_bytes: parseUnsignedByteString(read.observedBytes, `${context}.read.observedBytes`),
      }
    case 'RuntimeStoreMissing':
      return { store: item.store, status: 'missing' }
    case 'RuntimeStoreUnavailable':
      return { store: item.store, status: 'unavailable' }
    default:
      storeDecodeError(`${context}.read has unknown typename ${JSON.stringify(read.__typename)}`)
  }
}

function measuredBytes(entry: StoreSummary): number | null {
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

function completeStoreTotal(stores: readonly StoreSummary[]): number | null {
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

interface StoresHeaderSnapshot {
  readonly kind: 'loading' | 'ready' | 'unavailable'
  readonly summary: string
  readonly count: number
}

interface StoresErrorBoundaryProps {
  readonly expanded: boolean
  readonly onError: (reason: string) => void
  readonly children: ReactNode
}

interface StoresErrorBoundaryState {
  readonly errorReason: string | null
}

class StoresErrorBoundary extends Component<StoresErrorBoundaryProps, StoresErrorBoundaryState> {
  override state: StoresErrorBoundaryState = { errorReason: null }

  static getDerivedStateFromError(error: unknown): StoresErrorBoundaryState {
    const reason = error instanceof Error && error.message.trim().length > 0
      ? error.message
      : '런타임 관측 지표 미보고'
    return { errorReason: reason }
  }

  override componentDidCatch(error: unknown) {
    const reason = error instanceof Error && error.message.trim().length > 0
      ? error.message
      : '런타임 관측 지표 미보고'
    this.props.onError(reason)
  }

  override render() {
    if (this.state.errorReason !== null) {
      return html`<${StoresUnavailableBody} expanded=${this.props.expanded} reason=${this.state.errorReason} />`
    }
    return this.props.children
  }
}

function StoresUnavailableBody(props: { readonly expanded: boolean; readonly reason: string }) {
  if (!props.expanded) return null
  return html`
    <div className="hst-stores-body" data-testid="host-storage-stores-body">
      <div className="hst-empty">
        스토어 통계를 불러오지 못했습니다 (${props.reason})
      </div>
    </div>
  `
}

function formatStoreShare(percent: number): string {
  if (percent > 0 && percent < 1) return '<1%'
  if (percent > 99 && percent < 100) return '>99%'
  return `${percent.toFixed(0)}%`
}

function HostStorageCardStoreRow(props: {
  readonly storeRef: HostStorageCardStoreRow_store$key
  readonly shareTotal: number | null
  readonly rowIndex: number
}) {
  const raw = useFragment(hostStorageCardStoreRowFragment, props.storeRef)
  const entry = mapRelayRuntimeObservablesStore(raw, `stores[${props.rowIndex}]`)
  const share = entry.status === 'complete' && props.shareTotal !== null
    ? (entry.bytes / props.shareTotal) * 100
    : null
  const files = entry.status === 'complete'
    ? entry.files
    : entry.status === 'partial' ? entry.observed_files : null

  return html`
    <tr role="row">
      <th scope="row" role="rowheader" className="mono hst-store-name">${entry.store}</th>
      <td role="cell" className="mono tnum hst-num">
        ${storeSize(entry)}
        ${entry.status === 'partial' && html`
          <div className="hst-meta">${entry.reasons.map((reason) => partialReasonLabels[reason]).join(' · ')}</div>
        `}
      </td>
      <td role="cell" className="mono tnum hst-num hst-files">
        <span className="hst-compact-label" aria-hidden="true">파일 </span>${files !== null ? files.toLocaleString() : '—'}
      </td>
      ${props.shareTotal !== null && html`
        <td role="cell" className="hst-share">
          ${share === null ? '—' : html`
            <div className="hst-store-bar-cell">
              <div className="hst-store-bar-track" aria-hidden="true">
                <div className="hst-store-bar-fill" style=${{ width: `${share}%` }} />
              </div>
              <span className="mono tnum hst-store-share">${formatStoreShare(share)}</span>
            </div>
          `}
        </td>
      `}
      <td role="cell" className="mono tnum hst-time">${formatUnixTs(entry.observed_at)}</td>
    </tr>
  `
}

function HostStorageCardStoresBody(props: {
  readonly observablesRef: HostStorageCardStores_observables$key
  readonly expanded: boolean
  readonly refreshError: string | null
  readonly onSnapshot: (snapshot: StoresHeaderSnapshot) => void
}) {
  const data = useFragment(hostStorageCardStoresFragment, props.observablesRef)

  const sortedItems = useMemo(() => {
    if (data == null || !Array.isArray(data.stores)) {
      storeDecodeError('runtimeObservables.stores must be an array')
    }
    return data.stores
      .map((storeRef, index) => ({
        storeRef,
        summary: decodeStoreSummary(storeRef, `stores[${index}]`),
      }))
      .sort((a, b) => (measuredBytes(b.summary) ?? -1) - (measuredBytes(a.summary) ?? -1))
  }, [data])

  const summaries = useMemo(() => sortedItems.map((item) => item.summary), [sortedItems])
  const totalStoreBytes = completeStoreTotal(summaries)
  // A partial or zero total cannot be the denominator for any row.
  const shareTotal = totalStoreBytes !== null && totalStoreBytes > 0 ? totalStoreBytes : null
  const incompleteCount = summaries.filter((entry) => entry.status === 'partial' || entry.status === 'unavailable').length
  const summary = totalStoreBytes !== null
    ? `${summaries.length}개 · ${formatBinaryBytes(totalStoreBytes)}`
    : incompleteCount > 0
      ? `${summaries.length}개 중 ${incompleteCount}개 집계 미완료`
      : summaries.length === 0 ? '측정 대기' : '경로 없음'

  const { onSnapshot } = props
  useLayoutEffect(() => {
    onSnapshot({ kind: 'ready', summary, count: summaries.length })
  }, [onSnapshot, summaries.length, summary])

  if (!props.expanded) return null

  return html`
    <div className="hst-stores-body" data-testid="host-storage-stores-body">
      ${props.refreshError !== null && html`
        <div className="hst-meta" role="status" data-testid="host-storage-refresh-error">
          새로고침 실패: ${props.refreshError}
        </div>
      `}
      ${sortedItems.length > 0
        ? html`
            <table className="hst-store-table" role="table" aria-label="런타임 저장소별 사용량">
              <thead role="rowgroup">
                <tr role="row">
                  <th role="columnheader" scope="col">저장소</th>
                  <th role="columnheader" scope="col" className="hst-num">크기</th>
                  <th role="columnheader" scope="col" className="hst-num">파일</th>
                  ${shareTotal !== null && html`<th role="columnheader" scope="col">저장소 내 비중</th>`}
                  <th role="columnheader" scope="col" className="hst-time">측정 시각</th>
                </tr>
              </thead>
              <tbody role="rowgroup">
                ${sortedItems.map((item, idx) => html`
                  <${HostStorageCardStoreRow}
                    key=${item.summary.store}
                    storeRef=${item.storeRef}
                    shareTotal=${shareTotal}
                    rowIndex=${idx}
                  />
                `)}
              </tbody>
            </table>
          `
        : html`
            <div className="hst-empty">관측 대기</div>
          `}
    </div>
  `
}

function HostStorageCardStoresReader(props: {
  readonly queryRef: PreloadedQuery<HostStorageCardRuntimeObservablesQuery>
  readonly expanded: boolean
  readonly refreshError: string | null
  readonly onSnapshot: (snapshot: StoresHeaderSnapshot) => void
}) {
  const data = usePreloadedQuery<HostStorageCardRuntimeObservablesQuery>(
    hostStorageCardRuntimeObservablesQuery,
    props.queryRef,
  )
  return html`
    <${HostStorageCardStoresBody}
      observablesRef=${data.runtimeObservables}
      expanded=${props.expanded}
      refreshError=${props.refreshError}
      onSnapshot=${props.onSnapshot}
    />
  `
}

function StoresLoadingFallback(props: { readonly expanded: boolean }) {
  if (!props.expanded) return null
  return html`
    <div className="hst-stores-body" data-testid="host-storage-stores-body">
      <div className="hst-empty">런타임 스토어 통계 수집 중…</div>
    </div>
  `
}

export function HostStorageCard(props: HostStorageCardProps) {
  const { hostStorage, onInspect, fetchObservables = true } = props
  // Subscribe to sessionEpoch so account/workspace switches recreate the Relay Environment.
  const epoch = sessionEpoch.value
  const env = getRelayEnvironment()

  const decoded: HostDiskObservation | null = useMemo(
    () => decodeDiskObservation(hostStorage),
    [hostStorage],
  )
  const pressure = useMemo(() => classifyDiskPressure(decoded), [decoded])
  const hasStructuredFs = decoded?.filesystem != null
  const tone = pressureTone(pressure.level, decoded !== null)

  const [rawOpen, setRawOpen] = useState(false)
  const [storesOpenPref, setStoresOpenPref] = useState<boolean | null>(null)
  const [refreshState, setRefreshState] = useState<{
    readonly env: Environment
    readonly refreshing: boolean
    readonly error: string | null
  }>(() => ({ env, refreshing: false, error: null }))
  const [boundaryVersion, setBoundaryVersion] = useState(0)
  const [headerState, setHeaderState] = useState<{
    readonly env: Environment
    readonly snapshot: StoresHeaderSnapshot
  }>(() => ({
    env,
    snapshot: { kind: 'loading', summary: '불러오는 중…', count: 0 },
  }))

  const [activeEntry, setActiveEntry] = useState<{
    readonly env: Environment
    readonly entry: PreloadedObservables
  } | null>(() => {
    if (!fetchObservables) return null
    const existing = preloadedByEnvironment.get(env)
    return existing && !existing.isDisposed ? { env, entry: existing } : null
  })
  const [settledEntry, setSettledEntry] = useState<{
    readonly entry: PreloadedObservables
    readonly outcome: ObservablesOutcome
  } | null>(null)

  const refreshAbortRef = useRef<AbortController | null>(null)
  const currentEntryRef = useRef<PreloadedObservables | null>(activeEntry?.entry ?? null)

  const effectiveRefreshing = refreshState.env === env ? refreshState.refreshing : false
  const effectiveRefreshError = refreshState.env === env ? refreshState.error : null

  const effectiveEntry: PreloadedObservables | null = (() => {
    if (!fetchObservables) return null
    if (activeEntry && activeEntry.env === env && !activeEntry.entry.isDisposed) {
      return activeEntry.entry
    }
    const existing = preloadedByEnvironment.get(env)
    return existing && !existing.isDisposed ? existing : null
  })()

  const effectiveOutcome: ObservablesOutcome | null =
    effectiveEntry === null
      ? null
      : settledEntry?.entry === effectiveEntry
        ? settledEntry.outcome
        : effectiveEntry.outcome

  const effectiveHeader: StoresHeaderSnapshot = headerState.env === env
    ? headerState.snapshot
    : effectiveOutcome !== null && !effectiveOutcome.ok
      ? { kind: 'unavailable', summary: observablesErrorReason(effectiveOutcome.error), count: 0 }
      : { kind: 'loading', summary: '불러오는 중…', count: 0 }

  useEffect(() => {
    setRefreshState({ env, refreshing: false, error: null })
    if (!fetchObservables) {
      currentEntryRef.current = null
      setActiveEntry(null)
      setSettledEntry(null)
      return
    }
    const entry = createPreloadedObservables(env)
    currentEntryRef.current = entry
    setActiveEntry({ env, entry })
    return () => {
      refreshAbortRef.current?.abort()
      refreshAbortRef.current = null
      const cached = preloadedByEnvironment.get(env)
      if (cached) {
        cached.dispose()
      }
      const current = currentEntryRef.current
      currentEntryRef.current = null
      if (current) {
        current.dispose()
      }
    }
  }, [env, fetchObservables])

  useEffect(() => {
    if (!activeEntry) return
    const { env: entryEnv, entry } = activeEntry
    const applyOutcome = (outcome: ObservablesOutcome) => {
      if (entry.isDisposed) return
      setSettledEntry({ entry, outcome })
      if (!outcome.ok) {
        setHeaderState({
          env: entryEnv,
          snapshot: { kind: 'unavailable', summary: observablesErrorReason(outcome.error), count: 0 },
        })
      }
    }
    if (entry.outcome !== null) {
      applyOutcome(entry.outcome)
      return
    }
    let cancelled = false
    void entry.promise.then((outcome) => {
      if (!cancelled) applyOutcome(outcome)
    })
    return () => {
      cancelled = true
    }
  }, [activeEntry])

  const handleSnapshot = useCallback((snapshot: StoresHeaderSnapshot) => {
    setHeaderState((prev) => {
      if (
        prev.env === env
        && prev.snapshot.kind === snapshot.kind
        && prev.snapshot.summary === snapshot.summary
        && prev.snapshot.count === snapshot.count
      ) {
        return prev
      }
      return { env, snapshot }
    })
  }, [env])

  const handleBoundaryError = useCallback((reason: string) => {
    setHeaderState({
      env,
      snapshot: { kind: 'unavailable', summary: reason, count: 0 },
    })
  }, [env])

  const storesBusy = effectiveRefreshing || effectiveHeader.kind === 'loading'
  const handleRefresh = useCallback(() => {
    if (!fetchObservables || storesBusy) return
    const targetEnv = getRelayEnvironment()

    if (
      effectiveHeader.kind === 'unavailable'
      || effectiveEntry === null
      || effectiveOutcome === null
      || !effectiveOutcome.ok
    ) {
      setRefreshState({ env: targetEnv, refreshing: false, error: null })
      setHeaderState({
        env: targetEnv,
        snapshot: { kind: 'loading', summary: '불러오는 중…', count: 0 },
      })
      const nextEntry = createPreloadedObservables(targetEnv, { force: true })
      currentEntryRef.current = nextEntry
      setActiveEntry({ env: targetEnv, entry: nextEntry })
      setSettledEntry(null)
      setBoundaryVersion((v) => v + 1)
      return
    }

    // Non-suspending in-place refresh: keeps visible rows mounted while Relay
    // updates the normalized store on completion, with a per-caller deadline.
    refreshAbortRef.current?.abort()
    const controller = new AbortController()
    refreshAbortRef.current = controller
    const startEpoch = currentSessionEpoch()
    setRefreshState({ env: targetEnv, refreshing: true, error: null })
    void fetchRelayQuery<HostStorageCardRuntimeObservablesQuery>(
      hostStorageCardRuntimeObservablesQuery,
      {},
      {
        environment: targetEnv,
        signal: controller.signal,
        timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      },
    ).then((result) => {
      if (refreshAbortRef.current === controller) {
        refreshAbortRef.current = null
      }
      if (controller.signal.aborted || !isEpochCurrent(startEpoch)) return
      if (!result.ok) {
        setRefreshState({
          env: targetEnv,
          refreshing: false,
          error: observablesErrorReason(result.error),
        })
        return
      }
      setRefreshState({ env: targetEnv, refreshing: false, error: null })
    })
  }, [effectiveHeader.kind, effectiveEntry, effectiveOutcome, storesBusy, fetchObservables])

  const fs = decoded?.filesystem ?? null
  const capacityPct = fs?.capacityPercent ?? null
  const clampedPct = capacityPct !== null ? Math.max(0, Math.min(100, capacityPct)) : null
  const exhaustionTotal = decoded?.exhaustionTotal ?? 0
  const recentEnospc = isEnospcExhausted(decoded)

  const storesExpanded = storesOpenPref ?? (
    effectiveHeader.kind === 'ready' && effectiveHeader.count > 0 && effectiveHeader.count <= 5
  )

  return html`
    <section className="hst-card" data-testid="sandbox-host-storage" aria-label="호스트 스토리지">
      <div className="hst-head">
        <h2 ref=${props.headingRef} tabIndex=${-1}>호스트 스토리지</h2>
        <span className="hst-badge" data-tone=${tone} data-testid="host-storage-status-badge">
          ${pressureBadgeLabel(pressure.level, decoded !== null)}
        </span>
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
                ${clampedPct !== null && html`
                  <div className="hst-bar-track" role="meter" aria-label="호스트 디스크 사용률"
                    aria-valuemin=${0} aria-valuemax=${100} aria-valuenow=${clampedPct}
                    aria-valuetext=${`${clampedPct.toFixed(1)}%`}>
                    <div className="hst-bar-fill" data-tone=${tone} style=${{ width: `${clampedPct}%` }} />
                  </div>
                `}
              </div>
            `
          : html`
              <div className="hst-empty">
                ${hostStorage ? '파일시스템 측정값 미보고' : '호스트 스토리지 정보 미보고'}
              </div>
            `}

      <!-- Runtime store observations (Relay 21 Hooks + Suspense + ErrorBoundary) -->
      ${fetchObservables && html`
        <div className="hst-stores" data-testid="host-storage-masc-stores">
          <div className="hst-stores-head">
            <button
              type="button"
              className="ap-disclosure-trigger hst-stores-trigger"
              data-testid="host-storage-stores-toggle"
              aria-expanded=${storesExpanded}
              onClick=${() => setStoresOpenPref(!storesExpanded)}
            >
              <span className="hst-stores-summary">
                <span>런타임 저장소</span>
                <span className="mono tnum hst-meta">
                  ${!storesExpanded && effectiveRefreshError !== null && effectiveHeader.kind === 'ready'
                    ? `${effectiveHeader.summary} · ${effectiveRefreshError}`
                    : effectiveHeader.summary}
                </span>
              </span>
              <span aria-hidden="true">${storesExpanded ? '▾' : '▸'}</span>
            </button>
            <button
              type="button"
              className="btn-ghost hst-btn-sm"
              aria-label="런타임 저장소 새로고침"
              aria-disabled=${storesBusy}
              aria-busy=${storesBusy}
              onClick=${handleRefresh}
            >
              ${storesBusy ? '갱신 중…' : '새로고침'}
            </button>
          </div>

          <${RelayEnvironmentProvider} environment=${env}>
            <${StoresErrorBoundary}
              key=${`${epoch}:${boundaryVersion}`}
              expanded=${storesExpanded}
              onError=${handleBoundaryError}
            >
              <${Suspense} fallback=${html`<${StoresLoadingFallback} expanded=${storesExpanded} />`}>
                ${effectiveEntry !== null && effectiveOutcome?.ok
                  ? html`
                      <${HostStorageCardStoresReader}
                        queryRef=${effectiveEntry.queryRef}
                        expanded=${storesExpanded}
                        refreshError=${effectiveRefreshError}
                        onSnapshot=${handleSnapshot}
                      />
                    `
                  : effectiveOutcome !== null && !effectiveOutcome.ok
                    ? html`
                        <${StoresUnavailableBody}
                          expanded=${storesExpanded}
                          reason=${observablesErrorReason(effectiveOutcome.error)}
                        />
                      `
                    : html`<${StoresLoadingFallback} expanded=${storesExpanded} />`}
              <//>
            <//>
          <//>
        </div>
      `}

      ${hostStorage && html`
        <div className="ap-disclosure hst-raw-disclosure">
          <button
            type="button"
            className="ap-disclosure-trigger"
            data-testid="sandbox-host-storage-toggle"
            aria-expanded=${rawOpen}
            onClick=${() => setRawOpen((v) => !v)}
          >
            <span>디스크 원본 데이터</span>
            <span aria-hidden="true">${rawOpen ? '▾' : '▸'}</span>
          </button>
          ${rawOpen && html`
            <div className="ap-disclosure-body" data-testid="sandbox-host-storage-body">
              ${onInspect && html`
                <button
                  type="button"
                  className="btn-ghost hst-btn-sm"
                  onClick=${() => onInspect({
                    title: '호스트 스토리지',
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
                  패널에서 열기
                </button>
              `}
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
      `}
    </section>
  `
}
