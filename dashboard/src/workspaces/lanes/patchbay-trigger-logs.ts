/**
 * Live Trigger & Webhook Activity Feed + Inline Receipt Viewer inside the
 * Patchbay inline drawer (`#/lanes?view=patchbay`).
 *
 * Reads the authoritative `GET /api/v1/external-activity` ledger (filtered to
 * `service === 'webhook'`) and fetches full signed ingress payloads on demand
 * via `GET /api/v1/lane-webhook-receipts/:receiptId`, so operators can verify
 * inbound triggers, outbound dispatches, and rejection reasons (`401 서명 불일치`,
 * `503 키 미설정`, `400 페이로드 오류`, etc.) without leaving Patchbay.
 */

import { html } from '../../lib/html'
import { connectorTimelinePath } from '../../routes/paths'
import { useCallback, useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { Copy, FileJson, Sparkles } from 'lucide-react'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { apiGet } from '../../core'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { pushShellToast } from '../../shell/shell-state'
import {
  ACTIVITY_DETAIL_LABELS,
  decodeActivity,
  fetchWebhookReceipt,
  type Receipt,
  type WebhookReceiptEvidence,
} from '../keepers/external-activity'

export type WebhookActivityRow = Extract<Receipt, { readonly service: 'webhook' }>

export type TriggerLogFilter = 'all' | 'inbound' | 'outbound' | 'errors'

const MAX_PREVIEW_CHARS = 32_768
const MAX_INITIAL_EMPTY_PAGES = 3
const EXTERNAL_ACTIVITY_PATH = '/api/v1/external-activity'

const LOG_TIME_FORMATTER: Intl.DateTimeFormat | null = (() => {
  try {
    return new Intl.DateTimeFormat('ko-KR', {
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      second: '2-digit',
      hour12: false,
    })
  } catch {
    return null
  }
})()

export function isWebhookActivityRow(row: Receipt): row is WebhookActivityRow {
  return row.service === 'webhook'
}

export function isErrorWebhookActivity(row: WebhookActivityRow): boolean {
  return row.kind === 'webhook_rejected' || (row.kind === 'webhook_out' && row.state !== 'confirmed')
}

export function filterWebhookActivity(
  entries: readonly WebhookActivityRow[],
  filter: TriggerLogFilter,
  installationFilter: string | null,
): readonly WebhookActivityRow[] {
  return entries.filter((row) => {
    if (installationFilter !== null && row.installation !== installationFilter) return false
    switch (filter) {
      case 'all':
        return true
      case 'inbound':
        return row.kind === 'webhook_in'
      case 'outbound':
        return row.kind === 'webhook_out'
      case 'errors':
        return isErrorWebhookActivity(row)
    }
  })
}

export function describeWebhookActivityRow(row: WebhookActivityRow): {
  readonly label: string
  readonly tone: 'ok' | 'warn' | 'err'
} {
  if (row.kind === 'webhook_in') {
    return { label: '수신됨', tone: 'ok' }
  }
  if (row.kind === 'webhook_rejected') {
    return { label: `거부됨 (HTTP ${row.http})`, tone: 'err' }
  }
  if (row.state === 'confirmed') {
    return { label: row.http !== null ? `발신 완료 (HTTP ${row.http})` : '발신 완료', tone: 'ok' }
  }
  if (row.state === 'unconfirmed') {
    return { label: row.http !== null ? `발신 미확인 (HTTP ${row.http})` : '발신 미확인', tone: 'warn' }
  }
  return { label: '발신 차단', tone: 'err' }
}

function formatLogTimestamp(tsSeconds: number): { readonly display: string; readonly iso: string | undefined } {
  const date = new Date(tsSeconds * 1000)
  if (Number.isNaN(date.getTime())) {
    return { display: String(tsSeconds), iso: undefined }
  }
  return {
    display: LOG_TIME_FORMATTER !== null ? LOG_TIME_FORMATTER.format(date) : date.toISOString(),
    iso: date.toISOString(),
  }
}

export function formatPayloadPreview(payload: unknown): { readonly preview: string; readonly full: string } {
  let full: string
  try {
    full = JSON.stringify(payload, null, 2) ?? String(payload)
  } catch {
    full = String(payload)
  }
  const preview = full.length > MAX_PREVIEW_CHARS
    ? `${full.slice(0, MAX_PREVIEW_CHARS)}\n… (표시 길이 제한으로 생략됨 — 전체 내용은 복사 버튼을 이용하세요)`
    : full
  return { preview, full }
}

async function copyText(label: string, text: string): Promise<void> {
  try {
    if (typeof navigator !== 'undefined' && navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text)
      pushShellToast(`${label} 복사됨`, 'success')
      return
    }
  } catch {
    // Fall through to toast below.
  }
  pushShellToast('클립보드에 복사하지 못했습니다. 직접 선택해 복사해 주세요.', 'info')
}

export interface PatchbayTriggerLogsPanelProps {
  readonly installationIds: readonly string[]
  readonly defaultInstallationId: string | null
  readonly refreshSeq: number
  readonly onOpenWizard?: () => void
}

type ReceiptDrawerState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'loading'; readonly rowId: string }
  | { readonly kind: 'loaded'; readonly rowId: string; readonly evidence: WebhookReceiptEvidence }
  | { readonly kind: 'error'; readonly rowId: string; readonly message: string }

export function PatchbayTriggerLogsPanel(props: PatchbayTriggerLogsPanelProps) {
  const { installationIds, defaultInstallationId, refreshSeq, onOpenWizard } = props

  const [rows, setRows] = useState<readonly WebhookActivityRow[]>([])
  const [nextCursor, setNextCursor] = useState<string | null>(null)
  const [scannedRawCount, setScannedRawCount] = useState(0)
  const [lastRawTs, setLastRawTs] = useState<number | null>(null)
  const [seenRawIds, setSeenRawIds] = useState<ReadonlySet<string>>(() => new Set())
  const [loading, setLoading] = useState(false)
  const [loadingMore, setLoadingMore] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const [filter, setFilter] = useState<TriggerLogFilter>('all')
  const [installScope, setInstallScope] = useState<string>(defaultInstallationId ?? '')
  const [receiptState, setReceiptState] = useState<ReceiptDrawerState>({ kind: 'idle' })

  useEffect(() => {
    setInstallScope(defaultInstallationId ?? '')
  }, [defaultInstallationId])

  const mountedRef = useRef(true)
  const listAbortRef = useRef<AbortController | null>(null)
  const listGenRef = useRef(0)
  const listInFlightRef = useRef<'idle' | 'first' | 'more'>('idle')
  const receiptAbortRef = useRef<AbortController | null>(null)
  const receiptGenRef = useRef(0)

  // Keep latest pagination state in refs so loadMore never reads stale closures.
  const paginationRef = useRef({ nextCursor, lastRawTs, seenRawIds, scannedRawCount })
  paginationRef.current = { nextCursor, lastRawTs, seenRawIds, scannedRawCount }

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      listAbortRef.current?.abort()
      receiptAbortRef.current?.abort()
      listGenRef.current += 1
      receiptGenRef.current += 1
      listInFlightRef.current = 'idle'
    }
  }, [])

  const clearReceipt = useCallback(() => {
    receiptAbortRef.current?.abort()
    receiptGenRef.current += 1
    setReceiptState({ kind: 'idle' })
  }, [])

  const loadFirstPage = useCallback(async () => {
    listAbortRef.current?.abort()
    const ctrl = new AbortController()
    listAbortRef.current = ctrl
    const gen = ++listGenRef.current
    const startEpoch = currentSessionEpoch()
    listInFlightRef.current = 'first'
    setLoading(true)
    setLoadingMore(false)
    setError(null)
    try {
      const collectedWebhooks: WebhookActivityRow[] = []
      const seen = new Set<string>()
      let cursor: string | null = null
      let lastTs: number | null = null
      let scanned = 0
      let pagesFetched = 0
      let scanError: string | null = null

      // Scan up to MAX_INITIAL_EMPTY_PAGES when chat channel activity dominates page 1.
      while (pagesFetched < MAX_INITIAL_EMPTY_PAGES) {
        const path: string = cursor === null
          ? EXTERNAL_ACTIVITY_PATH
          : `${EXTERNAL_ACTIVITY_PATH}?before=${encodeURIComponent(cursor)}`
        const res = await apiGet<ReturnType<typeof decodeActivity>>(path, {
          signal: ctrl.signal,
          timeoutMs: DEFAULT_GET_TIMEOUT_MS,
          decode: decodeActivity,
        })
        if (!mountedRef.current || ctrl.signal.aborted || listGenRef.current !== gen || !isEpochCurrent(startEpoch)) {
          return
        }
        if (!res.ok) {
          if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
          if (pagesFetched === 0) {
            setError(res.error.message || '수발신 기록을 불러오지 못했습니다.')
            return
          }
          scanError = res.error.message || '이전 기록을 불러오지 못했습니다.'
          break
        }
        const page = res.value
        if (lastTs !== null && page.entries.some((entry) => entry.ts > lastTs! || seen.has(entry.id))) {
          scanError = '기록 페이지 순서가 어긋났습니다. 상단 새로고침으로 최신 목록을 다시 불러와 주세요.'
          cursor = null
          break
        }
        for (const entry of page.entries) {
          seen.add(entry.id)
          if (isWebhookActivityRow(entry)) collectedWebhooks.push(entry)
        }
        scanned += page.entries.length
        lastTs = page.entries.at(-1)?.ts ?? lastTs
        cursor = page.next
        pagesFetched += 1
        if (collectedWebhooks.length > 0 || cursor === null) break
      }

      setRows(collectedWebhooks)
      setNextCursor(cursor)
      setLastRawTs(lastTs)
      setSeenRawIds(seen)
      setScannedRawCount(scanned)
      setError(scanError)
    } finally {
      if (listGenRef.current === gen) {
        listInFlightRef.current = 'idle'
        if (mountedRef.current) {
          setLoading(false)
          setLoadingMore(false)
        }
      }
    }
  }, [])

  useEffect(() => {
    void loadFirstPage()
  }, [loadFirstPage, refreshSeq])

  const handleLoadMore = async () => {
    const {
      nextCursor: cursor,
      lastRawTs: prevLastTs,
      seenRawIds: prevSeen,
      scannedRawCount: prevScanned,
    } = paginationRef.current
    if (cursor === null || listInFlightRef.current !== 'idle') return
    listAbortRef.current?.abort()
    const ctrl = new AbortController()
    listAbortRef.current = ctrl
    const gen = ++listGenRef.current
    const startEpoch = currentSessionEpoch()
    listInFlightRef.current = 'more'
    setLoadingMore(true)
    setError(null)
    try {
      const path = `${EXTERNAL_ACTIVITY_PATH}?before=${encodeURIComponent(cursor)}`
      const res = await apiGet(path, {
        signal: ctrl.signal,
        timeoutMs: DEFAULT_GET_TIMEOUT_MS,
        decode: decodeActivity,
      })
      if (!mountedRef.current || ctrl.signal.aborted || listGenRef.current !== gen || !isEpochCurrent(startEpoch)) {
        return
      }
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        setError(res.error.message || '이전 기록을 불러오지 못했습니다.')
        return
      }
      const page = res.value
      if (
        prevLastTs !== null
        && page.entries.some((entry) => entry.ts > prevLastTs || prevSeen.has(entry.id))
      ) {
        setError('기록 페이지 순서가 어긋났습니다. 상단 새로고침으로 최신 목록을 다시 불러와 주세요.')
        return
      }
      const nextSeen = new Set(prevSeen)
      for (const entry of page.entries) nextSeen.add(entry.id)
      const moreWebhookRows = page.entries.filter(isWebhookActivityRow)
      setRows((prev) => [...prev, ...moreWebhookRows])
      setNextCursor(page.next)
      setLastRawTs(page.entries.at(-1)?.ts ?? prevLastTs)
      setSeenRawIds(nextSeen)
      setScannedRawCount(prevScanned + page.entries.length)
    } finally {
      if (listGenRef.current === gen) {
        listInFlightRef.current = 'idle'
        if (mountedRef.current) {
          setLoading(false)
          setLoadingMore(false)
        }
      }
    }
  }

  const handleToggleReceipt = async (row: WebhookActivityRow) => {
    if (row.kind !== 'webhook_in' || row.receiptId === null) return
    if (receiptState.kind !== 'idle' && receiptState.rowId === row.id) {
      clearReceipt()
      return
    }
    receiptAbortRef.current?.abort()
    const ctrl = new AbortController()
    receiptAbortRef.current = ctrl
    const gen = ++receiptGenRef.current
    const startEpoch = currentSessionEpoch()
    setReceiptState({ kind: 'loading', rowId: row.id })
    try {
      const evidence = await fetchWebhookReceipt(row.receiptId, ctrl.signal)
      if (!mountedRef.current || ctrl.signal.aborted || receiptGenRef.current !== gen || !isEpochCurrent(startEpoch)) {
        return
      }
      if (evidence === null) {
        setReceiptState({ kind: 'idle' })
        return
      }
      setReceiptState({ kind: 'loaded', rowId: row.id, evidence })
    } catch (err) {
      if (!mountedRef.current || ctrl.signal.aborted || receiptGenRef.current !== gen || !isEpochCurrent(startEpoch)) {
        return
      }
      setReceiptState({
        kind: 'error',
        rowId: row.id,
        message: err instanceof Error ? err.message : '수신 원문을 불러오지 못했습니다.',
      })
    }
  }

  const availableInstalls = useMemo(() => {
    const set = new Set<string>(installationIds)
    for (const row of rows) set.add(row.installation)
    if (installScope !== '') set.add(installScope)
    return [...set].sort((a, b) => a.localeCompare(b))
  }, [installationIds, rows, installScope])

  const effectiveInstallFilter = installScope !== '' ? installScope : null
  const scopedRows = useMemo(
    () => (effectiveInstallFilter === null ? rows : rows.filter((r) => r.installation === effectiveInstallFilter)),
    [rows, effectiveInstallFilter],
  )
  const visibleRows = useMemo(
    () => filterWebhookActivity(rows, filter, effectiveInstallFilter),
    [rows, filter, effectiveInstallFilter],
  )

  // Drop or abort any receipt preview whose row disappeared after refresh or filter change.
  useEffect(() => {
    if (receiptState.kind === 'idle') return
    if (!visibleRows.some((r) => r.id === receiptState.rowId)) {
      clearReceipt()
    }
  }, [visibleRows, receiptState, clearReceipt])

  const counts = useMemo(() => ({
    all: scopedRows.length,
    inbound: scopedRows.filter((r) => r.kind === 'webhook_in').length,
    outbound: scopedRows.filter((r) => r.kind === 'webhook_out').length,
    errors: scopedRows.filter(isErrorWebhookActivity).length,
  }), [scopedRows])

  return html`
    <div className="pb-logs" data-testid="pb-trigger-logs">
      <div className="pb-logs-toolbar">
        <div className="pb-wiz-chips" role="group" aria-label="수발신 로그 분류">
          ${([
            { id: 'all' as const, label: '전체', count: counts.all },
            { id: 'inbound' as const, label: '수신 성공', count: counts.inbound },
            { id: 'outbound' as const, label: '발신', count: counts.outbound },
            { id: 'errors' as const, label: '거부 · 오류', count: counts.errors },
          ]).map((tab) => html`
            <button
              key=${tab.id}
              type="button"
              aria-pressed=${filter === tab.id}
              className="pb-wh-tab"
              data-active=${filter === tab.id ? 'true' : 'false'}
              data-testid=${`pb-log-filter-${tab.id}`}
              onClick=${() => setFilter(tab.id)}
            >
              ${tab.label} <small>${tab.count}</small>
            </button>
          `)}
        </div>
        <div className="pb-logs-controls">
          <select
            className="pb-logs-select mono"
            aria-label="설치 모듈 필터"
            data-testid="pb-log-install-select"
            value=${installScope}
            onChange=${(e: SyntheticEvent) => setInstallScope((e.currentTarget as HTMLSelectElement).value)}
          >
            <option value="">전체 모듈</option>
            ${availableInstalls.map((id) => html`<option key=${id} value=${id}>${id}</option>`)}
          </select>
          <a className="pb-btn pb-btn--sm pb-btn--quiet"
            href=${'#' + connectorTimelinePath(effectiveInstallFilter
              ? { kind: 'webhook', installation: effectiveInstallFilter }
              : { kind: 'service', service: 'webhook' })}>타임라인 열기</a>
        </div>
      </div>

      ${error !== null && html`
        <div className="ap-error" role="alert" data-testid="pb-log-error">${error}</div>
      `}

      ${loading && visibleRows.length === 0 && error === null && html`
        <div className="pb-wh-empty" role="status" data-testid="pb-log-loading">
          수발신 기록을 불러오는 중입니다...
        </div>
      `}

      ${!loading && !loadingMore && visibleRows.length === 0 && error === null && html`
        <div className="pb-wh-empty" data-testid="pb-log-empty">
          ${rows.length === 0 && nextCursor === null
            ? '기록된 수발신이 없습니다. 빠른 연결에서 신호를 설정한 뒤 전송 결과를 여기서 확인하세요.'
            : rows.length === 0 && nextCursor !== null
              ? `최근 외부 활동 ${scannedRawCount}건 중 Webhook · 트리거 기록이 없습니다. 아래 "이전 기록 더 보기"로 과거 기록을 더 확인할 수 있습니다.`
              : '선택한 필터 조건에 맞는 수발신 기록이 없습니다.'}
          ${rows.length === 0 && nextCursor === null && onOpenWizard !== undefined && html`
            <div style=${{ marginTop: 'var(--sp-2)' }}>
              <button
                type="button"
                className="pb-btn pb-btn--sm pb-btn--primary"
                onClick=${onOpenWizard}
              >
                <${Sparkles} size=${14} aria-hidden="true" /> 빠른 연결 열기
              </button>
            </div>
          `}
        </div>
      `}

      ${visibleRows.length > 0 && html`
        <ul className="pb-logs-list" aria-label="최근 트리거 및 Webhook 수발신 목록">
          ${visibleRows.map((row) => {
            const status = describeWebhookActivityRow(row)
            const detailLabel = row.detail !== null ? ACTIVITY_DETAIL_LABELS[row.detail] : null
            const canInspect = row.kind === 'webhook_in' && row.receiptId !== null
            const isOpen = receiptState.kind !== 'idle' && receiptState.rowId === row.id
            const formattedTs = formatLogTimestamp(row.ts)
            return html`
              <li key=${row.id} className="pb-log-row" data-testid=${`pb-log-row-${row.id}`}>
                <div className="pb-log-row-main">
                  <div className="pb-log-row-left">
                    <span className="pb-wh-badge" data-tone=${status.tone}>${status.label}</span>
                    <strong className="mono">${row.installation}</strong>
                    ${row.label !== null && html`<span className="pb-log-binding mono">/ ${row.label}</span>`}
                    ${row.keeper !== null && html`<span className="pb-wh-proto-tag">@${row.keeper}</span>`}
                    ${detailLabel !== null && html`
                      <span className="pb-wh-badge" data-tone="warn" title=${row.detail ?? undefined}>${detailLabel}</span>
                    `}
                  </div>
                  <div className="pb-log-row-right">
                    <time className="pb-log-time mono" dateTime=${formattedTs.iso}>${formattedTs.display}</time>
                    ${canInspect && html`
                      <button
                        type="button"
                        className="pb-btn pb-btn--sm pb-btn--quiet"
                        data-testid=${`pb-log-receipt-btn-${row.id}`}
                        aria-expanded=${isOpen}
                        onClick=${() => void handleToggleReceipt(row)}
                      >
                        <${FileJson} size=${13} aria-hidden="true" />
                        ${isOpen ? '원문 닫기' : '원문 보기'}
                      </button>
                    `}
                  </div>
                </div>

                ${isOpen && receiptState.kind === 'loading' && html`
                  <div className="pb-log-receipt-box" role="status">수신 원문을 불러오는 중...</div>
                `}

                ${isOpen && receiptState.kind === 'error' && html`
                  <div className="ap-error" role="alert">${receiptState.message}</div>
                `}

                ${isOpen && receiptState.kind === 'loaded' && (() => {
                  const ev = receiptState.evidence
                  const { preview, full } = formatPayloadPreview(ev.payload)
                  return html`
                    <div className="pb-log-receipt-box" data-testid=${`pb-log-receipt-body-${row.id}`}>
                      <div className="pb-wiz-box-head">
                        <span className="pb-log-receipt-meta mono">
                          protocol=${ev.protocol} · out.${ev.outputId} · delivery=${ev.deliveryId} · sha256=${ev.bodySha256.slice(0, 12)}…
                        </span>
                        <button
                          type="button"
                          className="pb-btn pb-btn--sm pb-btn--quiet"
                          onClick=${() => void copyText('수신 원문 JSON', full)}
                        >
                          <${Copy} size=${12} aria-hidden="true" /> JSON 복사
                        </button>
                      </div>
                      <pre className="pb-receipt-pre"><code>${preview}</code></pre>
                    </div>
                  `
                })()}
              </li>
            `
          })}
        </ul>
      `}

      ${nextCursor !== null && html`
        <div className="pb-logs-more">
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet"
            data-testid="pb-log-load-more"
            disabled=${loading || loadingMore}
            onClick=${() => void handleLoadMore()}
          >
            ${loadingMore ? '불러오는 중...' : '이전 기록 더 보기'}
          </button>
        </div>
      `}
    </div>
  `
}
