/**
 * Reactive Shell State for Proposal A+.
 *
 * Manages:
 * - Collapsible 6-trunk rail preference (`[b]`, 208px ↔ 56px, auto-collapsing at <=1440px when Drawer opens)
 * - Viewport breakpoints (the phone layout, `<=1440px` compact desktop)
 * - Single Read-Only `QuickPeekDrawer` overlay host (`inspect | queue_context | incidents`)
 * - Lazy Command Palette open/requested state (`⌘K`)
 * - Channel 1 Fast-Path Pending Tool Approvals & Keeper Asks (capability-gated!)
 * - Channel 3 Historical Incidents ring buffer (strictly isolated from Channel 2 Live SSOT!)
 * - Server version and build source identity metadata (surfaced in Provenance popover, never a top warning banner)
 * - Theme and contrast actions for the user preferences store
 * - Lightweight shell toast notifications
 */

import { batch, computed, signal, type ReadonlySignal } from '@preact/signals-react'
import { getPublic } from '../api/core'
import {
  activeWorkspaceId,
  authSession,
  canAccessMemberWorkspace,
  consumeBootstrapHealthPayload,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../core/auth'
import { graphql } from 'relay-runtime'
import { readDashboardGateQueue } from '../api/dashboard-gate-queue-read'
import { readOpenKeeperAsks, type OpenKeeperAsk } from '../api/keeper-asks-read'
import { decisionFailureText, mayBeDecided, readKeeperToolApprovals, type KeeperToolApprovalRow } from '../api/keeper-tool-approvals'
import { fetchRelayQuery, type FetchRelaySnapshotOptions } from '../core/relay-environment'
import type { StoreReadReceipt } from '../core/relay-store-read'
import { apiGet, apiMutate, decodeFailed, type ApiError } from '../core/transport'
import { NAV_SUBTAB_COPY, resolveCopy } from '../lib/copy'
import { addonAsks, LANE_ADDON_ASKS_KEY, readLaneAddonAsks, watchAddonAsks } from '../workspaces/runtime/addon-asks-read'
import type { LaneAddonAskRow, LaneAddonAsksResponse } from '../workspaces/runtime/types'
import { awaitingGoals, inboxGoalsRead, type AwaitingGoal } from '../workspaces/work/inbox-goals'
import type { ToolApprovalWait } from '../workspaces/work/types'
import {
  awaitToolRead, beginInboxDecision, checkingToolDecisions, deliverInboxReceipt, endInboxDecision,
  finishToolReads, INBOX_TOOL_APPROVALS_KEY, inboxDecisions, inboxToolWaits, lastInboxRequest,
  matchesToolDecision, toolDecisionPhase, toolDecisionTarget,
} from './inbox-decisions'
import type {
  ShellStateHostDiskQuery,
  ShellStateHostDiskQuery$data,
} from '../__generated__/ShellStateHostDiskQuery.graphql'
import type { ShellVerificationRequestsQuery } from '../__generated__/ShellVerificationRequestsQuery.graphql'
import { earliestFirst } from '../lib/earliest-first'
import { readInstantMs } from '../lib/format-time'
import { mutationOutbox, runOutboxMutation } from '../core/mutation-outbox'
import { resourceCache, type Observed } from '../core/resource-cache'
import { observerSseInstanceId, subscribeObserverFrames, subscribeObserverResync } from '../core/observer'
import { followReads, readNotice, type ServerRead } from '../core/observer-notice'
import { activeContrast, activeTheme, updateUserPrefs } from '../lib/user-prefs'
import { readCode, type CodeRead, type SentCode } from '../lib/wire-decode'
import {
  DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS, TRANSPORT_RETRY_BASE_MS, TRANSPORT_RETRY_JITTER_MS, TRANSPORT_RETRY_MAX_MS,
} from '../config/constants'
import { mapRelayReviewObservation, type ReviewObservation } from '../lib/review-observation'
import {
  formatVerificationCoverageDetails,
  readVerificationCoverage,
} from '../lib/verification-coverage'
import { KEEPER_ANSWER_LOCKED } from '../lib/gate-approval-labels'
import type { WorkspaceInspectPayload } from '../workspaces/types'
import type { AskProgress } from '../workspaces/work/ask-answer'
import { clearShellNotifications } from './notifications/store'
import { isRecord } from '../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../lib/json-coerce'

const shellVerificationRequestsQuery = graphql`
  query ShellVerificationRequestsQuery {
    verificationRequests(view: AWAITING) {
      truncated
      backlogError
      backlogRecovery
      awaitingUnresolvedTotal
      unreadableTotal
      requests {
        requestId
        taskId
        taskTitle
        createdAt
        submittedBy
        review {
          state
          detail
          actor
        }
      }
    }
  }
`

function mapShellPendingVerifications(
  requests: ShellVerificationRequestsQuery['response']['verificationRequests']['requests'],
  workspaceId: string,
): readonly PendingVerificationItem[] {
  const items: PendingVerificationItem[] = []
  for (const row of requests) {
    const requestId = asNonEmptyString(row.requestId)
    const taskId = asNonEmptyString(row.taskId)
    if (!requestId || !taskId) continue
    const title = asNonEmptyString(row.taskTitle) ?? taskId
    const worker = asNonEmptyString(row.submittedBy)
    items.push({
      requestId,
      taskId,
      title,
      worker,
      waitingSinceMs: readInstantMs(typeof row.createdAt === 'string' ? row.createdAt : null),
      review: mapRelayReviewObservation(row.review),
      workspaceId,
    })
  }
  // Longest wait first: the overlay shows the head of this list.
  return earliestFirst(items, (item) => item.waitingSinceMs)
}

const RAIL_STORAGE_KEY = 'masc.shell.rail_expanded'
const MAX_INCIDENTS = 100
const MAX_TOASTS = 5

// ── Viewport & Rail Layout ──────────────────────────────────────────────

function readViewportWidth(): number {
  return typeof window === 'undefined' ? 1440 : window.innerWidth
}

function readViewportHeight(): number {
  return typeof window === 'undefined' ? 900 : window.innerHeight
}

// A phone's short side in CSS px is at most this (an iPhone 13 Pro Max is 428); a
// tablet's is 744 or more.
const PHONE_SHORT_SIDE_MAX = 500
// Narrow desktop / portrait tablet viewports (< 1024px) auto-collapse the rail
// so a stale desktop preference does not eat 208px out of a 768px tablet.
const RAIL_AUTO_COLLAPSE_BELOW = 1024

function isCoarsePointer(): boolean {
  if (typeof window === 'undefined' || typeof window.matchMedia !== 'function') return false
  return window.matchMedia('(pointer: coarse)').matches
}

// The screen's short side does not turn with the phone, and an on-screen keyboard
// or a short window does not change it. A browser that reports no screen size (0,
// as jsdom and some embedded views do) gives null: unknown, so the width decides.
function readScreenShortSide(): number | null {
  if (typeof window === 'undefined') return null
  const rawShort = Math.min(window.screen.width, window.screen.height)
  if (!Number.isFinite(rawShort) || rawShort <= 0) return null
  const rawLong = Math.max(window.screen.width, window.screen.height)
  const dpr = Number.isFinite(window.devicePixelRatio) && window.devicePixelRatio > 1
    ? window.devicePixelRatio
    : 1
  const vpShort = Math.min(window.innerWidth, window.innerHeight)
  const vpLong = Math.max(window.innerWidth, window.innerHeight)
  // Some Android WebViews / in-app browsers report physical pixels in `window.screen`
  // (e.g. 1080×2400 at DPR=3 while the CSS viewport is 800×360). Only convert to CSS px
  // on coarse-pointer touch screens when the CSS viewport physically fits inside the
  // DPR-normalized screen, so HiDPI desktops, browser zoom, and tablet split views are
  // never misclassified as phones.
  if (
    dpr > 1
    && isCoarsePointer()
    && Number.isFinite(vpLong) && vpLong > 0
    && Number.isFinite(vpShort) && vpShort > 0
  ) {
    const cssLong = rawLong / dpr
    const cssShort = rawShort / dpr
    if (
      vpLong <= cssLong + 4
      && vpShort <= cssShort + 4
      && (rawShort > vpLong * 1.5 || (rawLong > vpLong * 1.35 && rawShort > vpShort * 1.35))
    ) {
      return cssShort
    }
  }
  return rawShort
}

function readInitialRailExpanded(): boolean {
  if (typeof window === 'undefined') return true
  try {
    const stored = localStorage.getItem(RAIL_STORAGE_KEY)
    if (stored === '0' || stored === 'false') return false
    if (stored === '1' || stored === 'true') return true
  } catch { /* storage unavailable */ }
  return window.innerWidth >= RAIL_AUTO_COLLAPSE_BELOW
}

export const viewportWidth = signal<number>(readViewportWidth())
export const viewportHeight = signal<number>(readViewportHeight())
export const screenShortSide = signal<number | null>(readScreenShortSide())
// The phone layout: a window narrower than a tablet, or a phone's screen held either
// way (an iPhone on its side is 926×428; a tablet's short side is 744 or more). A page
// zoomed so far that the screen's short side counts 500 CSS px or less gets it too. The
// app marks it as data-mobile on the root and the shell, and phone CSS reads that mark,
// not a width of its own.
export const isMobileViewport = computed<boolean>(() => {
  const short = screenShortSide.value
  return viewportWidth.value < 768 || (short !== null && short <= PHONE_SHORT_SIDE_MAX)
})
// A phone held on its side: wider than its screen's short side, which no
// on-screen keyboard changes. A browser that reports no screen size gives the
// window's height for it, which a keyboard can shorten on some phones.
export const isPhoneOnItsSide = computed<boolean>(() => {
  if (!isMobileViewport.value) return false
  const short = screenShortSide.value
  return short !== null
    ? short <= PHONE_SHORT_SIDE_MAX && viewportWidth.value > short
    : viewportHeight.value <= PHONE_SHORT_SIDE_MAX && viewportWidth.value > viewportHeight.value
})
export const isCompactDesktop = computed<boolean>(() => viewportWidth.value <= 1440)
// The place in a sideways phone's Keeper bar, after the name, where the
// Keeper's one-row header goes (top-bar.ts holds it, keeper-header.ts fills it).
export const keeperBarSlot = signal<HTMLElement | null>(null)

export const railPreferredExpanded = signal<boolean>(readInitialRailExpanded())
const railExpandedInNarrow = signal<boolean>(false)

export type ShellOverlay =
  | null
  | { readonly kind: 'inspect'; readonly payload: WorkspaceInspectPayload; readonly epoch: number }
  | { readonly kind: 'queue_context' }
  | { readonly kind: 'incidents' }
  | { readonly kind: 'notifications' }

export const activeOverlay = signal<ShellOverlay>(null)
// Inspect payloads can contain workspace-owned data and render closures.
export const currentShellOverlay = computed<ShellOverlay>(() => {
  const overlay = activeOverlay.value
  return overlay?.kind === 'inspect' && overlay.epoch !== sessionEpoch.value ? null : overlay
})
export const commandPaletteOpen = signal<boolean>(false)
export const commandPaletteMounted = signal<boolean>(false)
export const shortcutHelpOpen = signal<boolean>(false)
export const shortcutHelpMounted = signal<boolean>(false)
/** The connection and build panel. It hangs from its sign in the top bar, which shows while something is wrong or this is open. */
export const connectionPanelOpen = signal<boolean>(false)
export const mobileMoreOpen = signal<boolean>(false)

/**
 * Effective desktop rail expansion:
 * - Auto-collapses to `56px` on `<1024px` tablet/narrow viewports unless explicitly
 *   expanded via `toggleRail()` while narrow, ignoring stale desktop `'1'` storage.
 * - Auto-collapses to `56px` at `<=1440px` whenever Quick-Peek Drawer / Overlay opens
 *   so main content never overflows horizontally (`scrollWidth <= clientWidth`).
 */
export const railExpanded = computed<boolean>(() => {
  if (isMobileViewport.value) return false
  if (isCompactDesktop.value && currentShellOverlay.value !== null) return false
  if (viewportWidth.value < RAIL_AUTO_COLLAPSE_BELOW) return railExpandedInNarrow.value
  return railPreferredExpanded.value
})

export function toggleRail(): void {
  if (viewportWidth.peek() < RAIL_AUTO_COLLAPSE_BELOW) {
    railExpandedInNarrow.value = !railExpandedInNarrow.peek()
    return
  }
  const next = !railPreferredExpanded.peek()
  railPreferredExpanded.value = next
  try {
    if (typeof localStorage !== 'undefined') {
      localStorage.setItem(RAIL_STORAGE_KEY, next ? '1' : '0')
    }
  } catch { /* storage unavailable */ }
}

export function openInspectDrawer(payload: WorkspaceInspectPayload): void {
  activeOverlay.value = { kind: 'inspect', payload, epoch: currentSessionEpoch() }
}

/** A denied shortcut remains available to the browser. */
export function toggleQueueContextOverlay(): boolean {
  const cur = activeOverlay.peek()
  if (cur?.kind !== 'queue_context' && !canAccessMemberWorkspace(authSession.peek())) return false
  activeOverlay.value = cur?.kind === 'queue_context' ? null : { kind: 'queue_context' }
  return true
}

export function toggleIncidentsOverlay(): void {
  const cur = activeOverlay.peek()
  if (cur?.kind === 'incidents') {
    activeOverlay.value = null
  } else {
    batch(() => {
      markAllIncidentsRead()
      activeOverlay.value = { kind: 'incidents' }
    })
  }
}

/**
 * Unlike incidents, opening the notification panel does not mark everything
 * read: rows keep their own read state, and only what arrives while the panel
 * is on screen is seen at once.
 */
export function toggleNotificationsOverlay(): void {
  const cur = activeOverlay.peek()
  activeOverlay.value = cur?.kind === 'notifications' ? null : { kind: 'notifications' }
}

export function closeActiveOverlay(): void {
  activeOverlay.value = null
}

export function openCommandPalette(): void {
  batch(() => {
    shortcutHelpOpen.value = false
    commandPaletteMounted.value = true
    commandPaletteOpen.value = true
  })
}

export function closeCommandPalette(): void {
  commandPaletteOpen.value = false
}

export function unmountCommandPalette(): void {
  batch(() => {
    commandPaletteOpen.value = false
    commandPaletteMounted.value = false
  })
}

export function toggleCommandPalette(): void {
  if (commandPaletteOpen.peek()) {
    closeCommandPalette()
  } else {
    openCommandPalette()
  }
}

export function openShortcutHelp(): void {
  batch(() => {
    commandPaletteOpen.value = false
    shortcutHelpMounted.value = true
    shortcutHelpOpen.value = true
  })
}

export function closeShortcutHelp(): void {
  shortcutHelpOpen.value = false
}

export function unmountShortcutHelp(): void {
  batch(() => {
    shortcutHelpOpen.value = false
    shortcutHelpMounted.value = false
  })
}

export function toggleShortcutHelp(): void {
  if (shortcutHelpOpen.peek()) {
    closeShortcutHelp()
  } else {
    openShortcutHelp()
  }
}

function isPinchZoomed(): boolean {
  if (typeof window === 'undefined') return false
  const scale = window.visualViewport?.scale
  return typeof scale === 'number' && Number.isFinite(scale) && Math.abs(scale - 1) > 0.01
}

export function installViewportListener(): () => void {
  if (typeof window === 'undefined') return () => {}
  let pending: number | null = null
  const display: Screen & Partial<Pick<EventTarget, 'addEventListener' | 'removeEventListener'>> =
    window.screen
  const readDisplay = () => {
    if (isPinchZoomed()) return
    screenShortSide.value = readScreenShortSide()
  }
  const onResize = () => {
    // On iOS WebKit, pinch-zoom shrinks `window.innerWidth` inversely with
    // `visualViewport.scale`, which would flip a tablet or sideways phone across
    // layout breakpoints while zoomed. Ignore zoom-induced resize events.
    if (isPinchZoomed()) return
    batch(() => {
      viewportWidth.value = window.innerWidth
      viewportHeight.value = window.innerHeight
      if (window.innerWidth >= RAIL_AUTO_COLLAPSE_BELOW && railExpandedInNarrow.peek()) {
        railExpandedInNarrow.value = false
      }
      // A window moved to another display takes that display's screen.
      readDisplay()
    })
    // WebKit may still report the previous screen during the resize frame.
    // Read once after that frame has painted, including on browsers without
    // a Screen change event. A newer resize supersedes the pending read.
    if (typeof window.requestAnimationFrame !== 'function') return
    if (pending !== null) window.cancelAnimationFrame(pending)
    pending = window.requestAnimationFrame(() => {
      pending = window.requestAnimationFrame(() => {
        pending = null
        readDisplay()
      })
    })
  }
  onResize()
  window.addEventListener('resize', onResize, { passive: true })
  window.addEventListener('orientationchange', onResize, { passive: true })
  display.addEventListener?.('change', readDisplay)
  return () => {
    window.removeEventListener('resize', onResize)
    window.removeEventListener('orientationchange', onResize)
    display.removeEventListener?.('change', readDisplay)
    if (pending !== null) window.cancelAnimationFrame(pending)
  }
}

// ── Theme & Static High-Contrast Signals ────────────────────────────────

export function toggleThemeMode(): 'light' | 'dark' {
  const next = activeTheme.peek() === 'dark' ? 'light' : 'dark'
  updateUserPrefs({ theme: next })
  return next
}

export function toggleHighContrast(): 'normal' | 'high' {
  const next = activeContrast.peek() === 'high' ? 'normal' : 'high'
  updateUserPrefs({ contrast: next })
  return next
}

// ── Channel 3 Historical Incidents (Isolated from Ch2 Live SSOT!) ───────

export type IncidentSeverity = 'warn' | 'error' | 'info'

export interface HistoricalIncident {
  readonly id: string
  readonly ts: number
  readonly severity: IncidentSeverity
  readonly source: string
  readonly summary: string
  readonly detail?: string
  readonly read: boolean
  readonly dismissed: boolean
}

let incidentSeq = 0
const incidentsSignal = signal<readonly HistoricalIncident[]>([])
export const historicalIncidents: ReadonlySignal<readonly HistoricalIncident[]> = incidentsSignal

export const unreadIncidentCount = computed<number>(() =>
  incidentsSignal.value.filter((item) => !item.read && !item.dismissed).length,
)

export function recordIncident(input: {
  readonly severity: IncidentSeverity
  readonly source: string
  readonly summary: string
  readonly detail?: string
}): HistoricalIncident {
  const entry: HistoricalIncident = {
    id: `inc-${++incidentSeq}`,
    ts: Date.now(),
    severity: input.severity,
    source: input.source,
    summary: input.summary,
    detail: input.detail,
    read: activeOverlay.peek()?.kind === 'incidents',
    dismissed: false,
  }
  const next = [entry, ...incidentsSignal.peek()].slice(0, MAX_INCIDENTS)
  incidentsSignal.value = next
  return entry
}

export function markAllIncidentsRead(): void {
  const cur = incidentsSignal.peek()
  if (cur.every((i) => i.read)) return
  incidentsSignal.value = cur.map((i) => (i.read ? i : { ...i, read: true }))
}

export function dismissIncident(id: string): void {
  incidentsSignal.value = incidentsSignal.peek().map((i) =>
    i.id === id ? { ...i, dismissed: true, read: true } : i,
  )
}

export function clearDismissedIncidents(): void {
  incidentsSignal.value = incidentsSignal.peek().filter((i) => !i.dismissed)
}

// ── Host Disk Observation & Pressure Summary ────────────────────────────

export interface HostDiskFilesystem {
  readonly path: string | null
  readonly filesystem: string | null
  readonly mountedOn: string | null
  readonly totalBytes: number | null
  readonly usedBytes: number | null
  readonly availableBytes: number | null
  readonly capacityPercent: number | null
  readonly availablePercent: number | null
  readonly error: string | null
}

/** Why the server judged the disk as it did (`Keeper_disk_pressure.status_reasons_of`). */
const DISK_STATUS_REASONS = [
  'low_disk_space',
  'critical_disk_space',
  'disk_probe_unavailable',
  'storage_space_exhausted_enospc',
] as const
export type DiskStatusReason = typeof DISK_STATUS_REASONS[number]

/** The server's judgement of the disk (`Keeper_disk_pressure.rollup_status_of_health`). */
const DISK_STATUSES = ['ok', 'warning', 'critical', 'error', 'unavailable'] as const
export type DiskStatus = typeof DISK_STATUSES[number]

export interface HostDiskObservation {
  readonly mascRoot: string | null
  /** The server's judgement; a value this build does not know stays as written. */
  readonly status: CodeRead<DiskStatus>
  /** The server's `health_status`; `exhausted_enospc` while an ENOSPC is recent. */
  readonly healthStatus: string | null
  /** Blank reasons dropped; a reason this build does not know stays as written. */
  readonly statusReasons: readonly SentCode<DiskStatusReason>[]
  readonly exhaustionTotal: number | null
  readonly lastExhaustionTs: number | null
  readonly filesystem: HostDiskFilesystem | null
}

/**
 * The part of a disk observation the top bar draws: the server's judgement, the ENOSPC count, a probe
 * error and the used share. The top bar asks `hostDisk` for these alone; the Infra screen decodes the
 * whole observation from its own read.
 */
export interface DiskPressureReading {
  readonly status: CodeRead<DiskStatus>
  readonly healthStatus: string | null
  readonly exhaustionTotal: number | null
  readonly filesystem: {
    readonly capacityPercent: number | null
    readonly error: string | null
  } | null
}

export type DiskPressureLevel = 'ok' | 'warning' | 'critical' | 'exhausted' | 'unavailable'

export interface DiskPressureSummary {
  readonly level: DiskPressureLevel
  readonly label: string
  readonly detail: string
}

export function decodeDiskObservation(raw: unknown): HostDiskObservation | null {
  if (!isRecord(raw)) return null
  const fsRaw = isRecord(raw.filesystem) ? raw.filesystem : null
  const filesystem: HostDiskFilesystem | null = fsRaw
    ? {
        path: asNonEmptyString(fsRaw.path),
        filesystem: asNonEmptyString(fsRaw.filesystem),
        mountedOn: asNonEmptyString(fsRaw.mounted_on),
        totalBytes: asFiniteNumber(fsRaw.total_bytes),
        usedBytes: asFiniteNumber(fsRaw.used_bytes),
        availableBytes: asFiniteNumber(fsRaw.available_bytes),
        capacityPercent: asFiniteNumber(fsRaw.capacity_percent),
        availablePercent: asFiniteNumber(fsRaw.available_percent),
        error: asNonEmptyString(fsRaw.error),
      }
    : null
  const statusReasons: readonly unknown[] = Array.isArray(raw.status_reasons) ? raw.status_reasons : []
  const reasons = statusReasons
    .map((reason) => readCode(reason, DISK_STATUS_REASONS))
    .filter((reason): reason is SentCode<DiskStatusReason> => reason.kind !== 'absent')
  const mascRoot = asNonEmptyString(raw.masc_root)
  const status = readCode(raw.status, DISK_STATUSES)
  const healthStatus = asNonEmptyString(raw.health_status)
  const exhaustionTotal = asFiniteNumber(raw.storage_space_exhaustion_observations_total)
  const lastExhaustionTs = asFiniteNumber(raw.last_storage_space_exhaustion_ts)
  if (
    mascRoot === null
    && status === null
    && healthStatus === null
    && reasons.length === 0
    && exhaustionTotal === null
    && lastExhaustionTs === null
    && filesystem === null
  ) {
    return null
  }
  return {
    mascRoot,
    status,
    healthStatus,
    statusReasons: reasons,
    exhaustionTotal,
    lastExhaustionTs,
    filesystem,
  }
}

/**
 * Whether the server judged an ENOSPC recent when it measured. The server
 * owns the window (`Keeper_disk_pressure.classify_health`) and announces when
 * it ends, so the browser does not time it with its own clock.
 */
export function isEnospcExhausted(obs: DiskPressureReading | null): boolean {
  return obs?.healthStatus === 'exhausted_enospc'
}

/**
 * The level is the server's judgement (`Keeper_disk_pressure`), sent as
 * `status`: it warns and turns critical on the free space it measures. The
 * used share only labels the level; a threshold of its own here would warn
 * where the server says the disk is fine. The server announces a change only
 * when the used capacity crosses a half percent, fine enough for the
 * whole-percent label.
 */
export function classifyDiskPressure(obs: DiskPressureReading | null): DiskPressureSummary {
  if (!obs) {
    return { level: 'ok', label: '', detail: '' }
  }
  if (isEnospcExhausted(obs)) {
    return {
      level: 'exhausted',
      label: `ENOSPC ×${obs.exhaustionTotal}`,
      detail: `최근 디스크 공간 부족(ENOSPC) ${obs.exhaustionTotal}건 관측`,
    }
  }
  if (obs.filesystem?.error) {
    return {
      level: 'unavailable',
      label: '디스크 오류',
      detail: `호스트 디스크 상태 조회 실패: ${obs.filesystem.error}`,
    }
  }
  const pct = obs.filesystem?.capacityPercent ?? null
  const pctLabel = pct !== null ? `${Math.round(pct)}%` : null
  const unread = (detail: string): DiskPressureSummary => ({ level: 'unavailable', label: '디스크 상태 미확인', detail })
  const status = obs.status
  switch (status.kind) {
    case 'absent':
      return unread('서버가 호스트 디스크 판정을 보내지 않았습니다.')
    case 'unknown':
      return unread(`서버가 모르는 디스크 판정을 보냈습니다: ${status.raw}`)
    case 'known':
      switch (status.code) {
        case 'unavailable':
          return unread('서버가 호스트 디스크 상태를 확인하지 못했습니다.')
        // `error` is an ENOSPC the server saw; its health_status is caught
        // above, so this reads the judgement alone.
        case 'critical':
        case 'error':
          return {
            level: 'critical',
            label: pctLabel ? `디스크 ${pctLabel}` : '디스크 위험',
            detail: pctLabel
              ? `호스트 디스크 사용률 ${pctLabel} · 서버가 여유 공간이 위험하다고 판정했습니다`
              : `호스트 디스크 상태: ${status.code}`,
          }
        case 'warning':
          return {
            level: 'warning',
            label: pctLabel ? `디스크 ${pctLabel}` : '디스크 주의',
            detail: pctLabel
              ? `호스트 디스크 사용률 ${pctLabel} · 서버가 여유 공간이 적다고 판정했습니다`
              : '호스트 디스크 경고 상태',
          }
        case 'ok':
          return {
            level: 'ok',
            label: pctLabel ? `디스크 ${pctLabel}` : '',
            detail: pctLabel ? `호스트 디스크 사용률 ${pctLabel}` : '',
          }
      }
  }
}

export const hostDiskReading = signal<DiskPressureReading | null>(null)
export const diskPressureSummary = computed<DiskPressureSummary>(() =>
  classifyDiskPressure(hostDiskReading.value),
)

const shellStateHostDiskQuery = graphql`
  query ShellStateHostDiskQuery {
    hostDisk {
      status
      healthStatus
      exhaustionTotal
      filesystem {
        __typename
        ... on DashboardShellDiskFilesystemMeasured {
          capacityPercent
        }
        ... on DashboardShellDiskFilesystemProbeError {
          error
        }
      }
    }
  }
`

type RelayHostDisk = NonNullable<ShellStateHostDiskQuery$data['hostDisk']>

function mapRelayDiskStatus(status: RelayHostDisk['status']): CodeRead<DiskStatus> {
  switch (status) {
    case 'OK':
      return { kind: 'known', code: 'ok' }
    case 'WARNING':
      return { kind: 'known', code: 'warning' }
    case 'CRITICAL':
      return { kind: 'known', code: 'critical' }
    case 'ERROR':
      return { kind: 'known', code: 'error' }
    case 'UNAVAILABLE':
      return { kind: 'known', code: 'unavailable' }
    default: {
      const _: '%future added value' = status
      const raw = asNonEmptyString(String(_))
      return raw ? { kind: 'unknown', raw } : { kind: 'absent' }
    }
  }
}

function mapRelayDiskHealthStatus(health: RelayHostDisk['healthStatus']): string | null {
  switch (health) {
    case 'HEALTHY':
      return 'healthy'
    case 'LOW_SPACE':
      return 'low_space'
    case 'CRITICAL_SPACE':
      return 'critical_space'
    case 'EXHAUSTED_ENOSPC':
      return 'exhausted_enospc'
    case 'PROBE_UNAVAILABLE':
      return 'probe_unavailable'
    default: {
      const _: '%future added value' = health
      return asNonEmptyString(String(_))
    }
  }
}

function mapRelayDiskFilesystem(
  fs: RelayHostDisk['filesystem'],
): NonNullable<DiskPressureReading['filesystem']> {
  switch (fs.__typename) {
    case 'DashboardShellDiskFilesystemMeasured':
      return { capacityPercent: asFiniteNumber(fs.capacityPercent), error: null }
    case 'DashboardShellDiskFilesystemProbeError':
      return { capacityPercent: null, error: asNonEmptyString(fs.error) ?? 'disk probe error' }
    default: {
      const _: '%other' = fs.__typename
      return { capacityPercent: null, error: `Unknown DashboardShellDiskFilesystem union member: ${String(_)}` }
    }
  }
}

export function mapRelayHostDisk(
  disk: ShellStateHostDiskQuery$data['hostDisk'] | null | undefined,
): DiskPressureReading | null {
  if (!disk) return null
  return {
    status: mapRelayDiskStatus(disk.status),
    healthStatus: mapRelayDiskHealthStatus(disk.healthStatus),
    exhaustionTotal: asFiniteNumber(disk.exhaustionTotal),
    filesystem: mapRelayDiskFilesystem(disk.filesystem),
  }
}

export function updateHostDiskObservation(raw: unknown): HostDiskObservation | null {
  const decoded = decodeDiskObservation(raw)
  hostDiskReading.value = decoded
  return decoded
}

/**
 * The wait before the next try of a read that failed at the transport `failedReads` times in a row.
 * Tabs that failed together spread their next reads over the jitter.
 */
function transportRetryDelayMs(failedReads: number): number {
  const backoffMs = Math.min(TRANSPORT_RETRY_MAX_MS, TRANSPORT_RETRY_BASE_MS * 2 ** (failedReads - 1))
  return backoffMs + Math.random() * TRANSPORT_RETRY_JITTER_MS
}

/**
 * Keep the top bar's reading current while the authenticated shell is visible.
 * The server measures the disk and announces `host_disk` when its judgement,
 * the ENOSPC count, a probe error or the used share in half-percent steps
 * changes, and when a storage cleanup ends. The reading is taken from `hostDisk` on that announcement, after a
 * reconnect that may have dropped one, and when the page becomes visible again.
 * A read that fails at the transport, or passes its deadline, is read again
 * after the transport backoff.
 */
export function installHostDiskObservation(fetchImpl?: typeof fetch): () => void {
  let inflight: AbortController | null = null
  let readAgain = false
  let failedReads = 0
  let retryTimer: ReturnType<typeof setTimeout> | null = null
  const cancelRetry = () => {
    if (retryTimer !== null) clearTimeout(retryTimer)
    retryTimer = null
  }
  const retireRead = () => {
    inflight?.abort()
    inflight = null
    readAgain = false
    failedReads = 0
    cancelRetry()
  }
  const refresh = async (): Promise<void> => {
    if (
      (typeof document !== 'undefined' && document.visibilityState === 'hidden')
      || !canAccessMemberWorkspace(authSession.peek())
    ) return
    // A change announced during a read is read after it.
    if (inflight) {
      readAgain = true
      return
    }
    readAgain = false
    cancelRetry()

    const controller = new AbortController()
    const epoch = currentSessionEpoch()
    inflight = controller
    try {
      // Relay `fetchRelayQuery` sends `GET /graphql` with `cache: 'no-cache'`
      // so this read stays out of a flight another caller started before the
      // announcement. The deadline matters: while a read is open, announcements
      // only wait for it, so a stalled read would hold every later one.
      const result = await fetchRelayQuery<ShellStateHostDiskQuery>(
        shellStateHostDiskQuery,
        {},
        {
          signal: controller.signal,
          fetchImpl,
          timeoutMs: DEFAULT_GET_TIMEOUT_MS,
        },
      )
      if (controller.signal.aborted || !isEpochCurrent(epoch)) return
      if (!result.ok) {
        if (result.error.retryable) {
          failedReads += 1
          retryTimer = setTimeout(() => {
            retryTimer = null
            void refresh()
          }, transportRetryDelayMs(failedReads))
        }
        return
      }
      failedReads = 0
      hostDiskReading.value = mapRelayHostDisk(result.value.hostDisk)
    } finally {
      if (inflight === controller) {
        inflight = null
        if (readAgain) void refresh()
      }
    }
  }

  const onVisible = () => { void refresh() }
  const unsubAuth = authSession.subscribe((session) => {
    if (canAccessMemberWorkspace(session)) void refresh()
    else {
      retireRead()
      updateHostDiskObservation(null)
    }
  })
  let observedEpoch = currentSessionEpoch()
  const unsubEpoch = sessionEpoch.subscribe((epoch) => {
    if (epoch === observedEpoch) return
    observedEpoch = epoch
    retireRead()
    updateHostDiskObservation(null)
    void refresh()
  })
  const stopFollowing = followReads(['host_disk'], () => { void refresh() })
  if (typeof document !== 'undefined') document.addEventListener('visibilitychange', onVisible)
  return () => {
    unsubAuth()
    unsubEpoch()
    stopFollowing()
    if (typeof document !== 'undefined') document.removeEventListener('visibilitychange', onVisible)
    retireRead()
  }
}

// ── Build Source Identity & Connection Diagnostics (popover only) ───────

/** Status words of the `dashboard_surface` block in the `/health` body. */
const DASHBOARD_SURFACE_STATUSES = ['ok', 'mismatched', 'unknown', 'missing', 'unavailable'] as const

export type DashboardSurfaceStatus = typeof DASHBOARD_SURFACE_STATUSES[number]

// A source identity arrives as `Source_identity.to_string` writes it:
// `<commit>/clean` or `<commit>/modified:<digest>`, where a commit and a
// digest are 40 or 64 lowercase hex digits.
const SOURCE_IDENTITY_SEPARATOR = '/'
const SOURCE_IDENTITY_CLEAN = 'clean'
const SOURCE_IDENTITY_MODIFIED_PREFIX = 'modified:'
const SOURCE_IDENTITY_OBJECT_ID = /^(?:[0-9a-f]{40}|[0-9a-f]{64})$/
const SOURCE_IDENTITY_COMMIT_PREVIEW_LENGTH = 10

export interface BuildConnectionInfo {
  readonly version: string | null
  readonly serverSourceIdentity: string | null
  readonly bundleSourceIdentity: string | null
  readonly status: DashboardSurfaceStatus | null
  readonly mismatched: boolean
  readonly checkedAt: number | null
}

const UNCHECKED_BUILD_CONNECTION_INFO: BuildConnectionInfo = {
  version: null,
  serverSourceIdentity: null,
  bundleSourceIdentity: null,
  status: null,
  mismatched: false,
  checkedAt: null,
}

export const buildConnectionInfo = signal<BuildConnectionInfo>({ ...UNCHECKED_BUILD_CONNECTION_INFO })
let buildConnectionProbe: AbortController | null = null

function clearBuildConnectionInfo(): void {
  buildConnectionProbe?.abort()
  buildConnectionProbe = null
  buildConnectionInfo.value = { ...UNCHECKED_BUILD_CONNECTION_INFO }
}

interface ParsedHealthRecord {
  readonly version: string | null
  readonly serverSourceIdentity: string | null
  readonly bundleSourceIdentity: string | null
  readonly status: DashboardSurfaceStatus | null
}

function parseDashboardSurfaceStatus(raw: unknown): DashboardSurfaceStatus | null {
  return DASHBOARD_SURFACE_STATUSES.find((status) => status === raw) ?? null
}

/** The commit and state of `<commit>/clean` or `<commit>/modified:<digest>`; null for any other text. */
function parseSourceIdentity(identity: string): { readonly commit: string; readonly state: 'clean' | 'modified' } | null {
  const separatorAt = identity.indexOf(SOURCE_IDENTITY_SEPARATOR)
  if (separatorAt <= 0) return null
  const commit = identity.slice(0, separatorAt)
  if (!SOURCE_IDENTITY_OBJECT_ID.test(commit)) return null
  const state = identity.slice(separatorAt + 1)
  if (state === SOURCE_IDENTITY_CLEAN) return { commit, state: 'clean' }
  const digest = state.startsWith(SOURCE_IDENTITY_MODIFIED_PREFIX)
    ? state.slice(SOURCE_IDENTITY_MODIFIED_PREFIX.length)
    : ''
  return SOURCE_IDENTITY_OBJECT_ID.test(digest) ? { commit, state: 'modified' } : null
}

function parseReportedSourceIdentity(raw: unknown): string | null {
  return typeof raw === 'string' && parseSourceIdentity(raw) !== null ? raw : null
}

/** Each `dashboard_surface` field reads on its own: absent or of another type
 *  becomes null, and nothing is inferred from the other fields. */
function parseDashboardSurface(
  raw: unknown,
): Pick<BuildConnectionInfo, 'serverSourceIdentity' | 'bundleSourceIdentity' | 'status'> {
  if (!isRecord(raw)) return { serverSourceIdentity: null, bundleSourceIdentity: null, status: null }
  return {
    status: parseDashboardSurfaceStatus(raw.status),
    serverSourceIdentity: parseReportedSourceIdentity(raw.binary_source_identity),
    bundleSourceIdentity: parseReportedSourceIdentity(raw.dashboard_source_identity),
  }
}

function parseHealthRecord(raw: unknown, canReadSurface: boolean): ParsedHealthRecord {
  if (!isRecord(raw)) return { version: null, serverSourceIdentity: null, bundleSourceIdentity: null, status: null }
  return {
    version: asNonEmptyString(raw.version),
    ...parseDashboardSurface(canReadSurface ? raw.dashboard_surface : null),
  }
}

/** `<commit prefix> clean|modified` for a reported identity; null when nothing usable was reported. */
export function formatSourceIdentity(identity: string | null): string | null {
  if (identity === null) return null
  const parsed = parseSourceIdentity(identity)
  if (parsed === null) return null
  return `${parsed.commit.slice(0, SOURCE_IDENTITY_COMMIT_PREVIEW_LENGTH)} ${parsed.state}`
}

/** An automatic probe starts with bootstrap health. Member sessions read
 *  with their current credential. A shell without member access reads only
 *  the public version. The bootstrap fields remain available on fetch failure. */
export async function probeBuildConnectionInfo(opts: { readonly force?: boolean } = {}): Promise<void> {
  const startEpoch = currentSessionEpoch()
  const canReadSurface = canAccessMemberWorkspace(authSession.peek())
  // Detach the older read before starting another so the API client can drop
  // the shared request when this probe is its last subscriber.
  buildConnectionProbe?.abort()
  const probe = new AbortController()
  buildConnectionProbe = probe
  const reused = opts.force ? null : consumeBootstrapHealthPayload(startEpoch)
  let parsed = parseHealthRecord(reused, canReadSurface)
  if (reused === null || parsed.status === null) {
    try {
      if (canReadSurface) {
        const res = await apiGet<unknown>('/health', { signal: probe.signal })
        if (res.ok) parsed = parseHealthRecord(res.value, canReadSurface)
      } else {
        const payload = await getPublic<unknown>('/health', { signal: probe.signal })
        parsed = parseHealthRecord(payload, canReadSurface)
      }
    } catch { /* non-fatal diagnostic probe */ }
  }

  if (buildConnectionProbe !== probe) return
  buildConnectionProbe = null
  if (!isEpochCurrent(startEpoch)) return
  buildConnectionInfo.value = {
    ...parsed,
    mismatched: parsed.status === 'mismatched',
    checkedAt: Date.now(),
  }
}

export function openConnectionPanel(): void {
  connectionPanelOpen.value = true
  void probeBuildConnectionInfo({ force: true })
}

// ── Channel 1 Fast-Path Pending Approvals & Keeper Asks ─────────────────

export interface PendingApprovalItem {
  readonly approvalId: string
  readonly keeper: string
  readonly toolCallId: string
  readonly tool: string
  readonly args: string
  readonly question: string
  readonly because: string
  readonly askedAt: number | null
  /** Seconds after `askedAt` at which the wait times out, or null for durable waits with no wall-clock expiry. */
  readonly timeoutSec: number | null
  readonly workspaceId: string
  readonly revision: string
  /** Whether the server pushes this wait to the browsers of the operator's
   *  Admin accounts; null when it cannot say whose Keeper asks. */
  readonly pushedToOperator: boolean | null
  /** Whether the server lets this session answer it: an Admin for an Operator Keeper, only the owner for a Person's Keeper. */
  readonly viewerCanAnswer: boolean
}

/** A wait without a tool call id names no call an operator could answer, so it is not listed. */
function pendingApprovalsOf(
  rows: readonly KeeperToolApprovalRow[],
  workspaceId: string,
): readonly PendingApprovalItem[] {
  const items: PendingApprovalItem[] = []
  for (const row of rows) {
    if (!row.toolCallId) continue
    items.push({
      approvalId: row.approvalId,
      keeper: row.keeper,
      toolCallId: row.toolCallId,
      tool: row.tool,
      args: row.args,
      question: row.question,
      because: row.because,
      askedAt: row.askedAt,
      timeoutSec: row.timeoutSec,
      workspaceId,
      revision: row.revision,
      pushedToOperator: row.pushedToOperator,
      viewerCanAnswer: row.viewerCanAnswer,
    })
  }
  return items
}

export interface PendingAskItem extends Omit<OpenKeeperAsk, 'promptSummary'> {
  /** The first question's text, for a line that names the whole ask. */
  readonly prompt: string
  readonly workspaceId: string
}

export interface PendingGateItem {
  readonly id: string
  readonly keeper: string
  readonly toolName: string
  readonly phase: string
  /** Whether the row waits for a person rather than for the Auto Judge, as the
   *  server reads the mode of the row's Gate lane. */
  readonly waitsForPerson: boolean
  readonly waitingSec: number | null
  /** Unix seconds when the row began to wait, from the row's own `requested_at`.
   *  `waitingSec` is the server's count at the moment it built the payload;
   *  this is the instant a clock can count from. */
  readonly requestedAt: number | null
  readonly workspaceId: string
  /** Whether the server pushes this wait to the browsers of the operator's
   *  Admin accounts; null when it cannot say whose Keeper asks. */
  readonly pushedToOperator: boolean | null
}

export interface PendingVerificationItem {
  readonly requestId: string
  readonly taskId: string
  readonly title: string
  readonly worker: string | null
  /** When the request was made, in epoch ms. Null when the row names no instant. */
  readonly waitingSinceMs: number | null
  readonly review: ReviewObservation
  readonly workspaceId: string
}

export const pendingApprovals = signal<readonly PendingApprovalItem[]>([])
export const pendingAsks = signal<readonly PendingAskItem[]>([])
/** A transient error does not mean an operator answered the queue.
 *  Only the preview keeps the old rows. Submission still needs a fresh read. */
const lastQuestions = resourceCache.observeKeepingLastValue<LaneAddonAsksResponse>(LANE_ADDON_ASKS_KEY)
export const pendingAddonAsks = computed<readonly LaneAddonAskRow[]>(() => {
  const read = lastQuestions.value
  return canAccessMemberWorkspace(authSession.value) && read.kind === 'value' ? read.data.asks : []
})
/** The answer form actually shown in this session, including desktop split panes. */
export const visibleInboxAsk = signal<{ readonly askId: string; readonly epoch: number } | null>(null)
export { lastInboxRequest }
/** Set while a look on the Lanes screen shows every open question in this session. */
export const asksOnStage = signal<{ readonly epoch: number } | null>(null)
/** What is put down for the open questions, by ask id, in one session. `ask-progress.ts` reads and writes it. */
export const askProgress = signal<{ readonly epoch: number; readonly of: ReadonlyMap<string, AskProgress> } | null>(null)
/** The questions that were answered on this page, by ask id. A list that was read before still has them. */
export const recordedAsks = signal<ReadonlySet<string>>(new Set())
export const pendingGateApprovals = signal<readonly PendingGateItem[]>([])
export const pendingVerifications = signal<readonly PendingVerificationItem[]>([])
export const hitlLoading = signal<boolean>(false)

export type HitlSourceKey = 'approvals' | 'asks' | 'addon_asks' | 'gate' | 'planning' | 'verification'

export type HitlSourceState =
  | { readonly kind: 'unread' }
  | { readonly kind: 'ok' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'partial' | 'recovered'; readonly message: string }

export type HitlSourceStatusMap = Readonly<Record<HitlSourceKey, HitlSourceState>>

const DEFAULT_HITL_SOURCE_STATUS: HitlSourceStatusMap = {
  approvals: { kind: 'unread' },
  asks: { kind: 'unread' },
  addon_asks: { kind: 'unread' },
  gate: { kind: 'unread' },
  planning: { kind: 'unread' },
  verification: { kind: 'unread' },
}

export const hitlSourceStatus = signal<HitlSourceStatusMap>(DEFAULT_HITL_SOURCE_STATUS)

export const effectiveHitlSourceStatus = computed<HitlSourceStatusMap>(() => {
  const status = hitlSourceStatus.value
  const read = addonAsks.value
  if (!canAccessMemberWorkspace(authSession.value)) return status
  if (read.kind === 'failed') return { ...status, addon_asks: { kind: 'failed', message: read.error.message } }
  if (read.kind === 'value' && !read.stale) return { ...status, addon_asks: { kind: 'ok' } }
  return status
})

const noAwaitingGoals: readonly AwaitingGoal[] = []
/**
 * The Goals that wait for a person's confirmation, as the Relay store holds them. One confirmed on any screen leaves at
 * once. The store still holds them for a session that lost its access, and there the queue is `unread`.
 */
export const pendingGoalConfirmations = computed<readonly AwaitingGoal[]>(() =>
  hitlSourceStatus.value.planning.kind === 'unread' ? noAwaitingGoals : awaitingGoals.value.goals)

export interface HitlUncheckedSource {
  readonly key: HitlSourceKey
  readonly label: string
  readonly state: Exclude<HitlSourceState, { readonly kind: 'ok' }>
}

export const HITL_SOURCE_LABELS: Readonly<Record<HitlSourceKey, string>> = {
  approvals: '도구 승인',
  asks: 'Keeper 질문',
  addon_asks: 'Add-on 질문',
  gate: '채널 Gate',
  planning: 'Goal 확인',
  verification: '검증 대기',
}

export const hitlUncheckedSummary = computed<readonly HitlUncheckedSource[]>(() => {
  const map = effectiveHitlSourceStatus.value
  const out: HitlUncheckedSource[] = []
  for (const key of ALL_HITL_SOURCES) {
    const st = map[key]
    if (st.kind !== 'ok') {
      out.push({ key, label: HITL_SOURCE_LABELS[key], state: st })
    }
  }
  return out
})

export const inboxUncheckedSources = computed(
  () => hitlUncheckedSummary.value.filter((source) => source.key !== 'verification'),
)

export function uncheckedHitlStatusLabel(state: HitlUncheckedSource['state']): string {
  switch (state.kind) {
    case 'unread': return '조회 대기'
    case 'failed': return '조회 실패'
    case 'partial': return '일부만 확인'
    case 'recovered': return '복구본 · 읽기 전용'
  }
}

export function formatInboxPendingCount(count: number, unchecked: boolean): string {
  if (!unchecked) return String(count)
  return resolveCopy(count > 0
    ? { ko: `${count}건 표시 · 일부 미확인`, en: `${count} shown · some sources unchecked` }
    : { ko: '일부 미확인', en: 'Some sources unchecked' })
}

export function formatInboxBadge(pending: number, unchecked: boolean): string | null {
  if (pending > 0) {
    const count = pending > 99 ? '99+' : String(pending)
    return unchecked ? `${count}?` : count
  }
  return unchecked ? '?' : null
}

export const inboxPendingCount = computed<number>(
  () =>
    pendingApprovals.value.length
    + pendingAsks.value.length
    + pendingAddonAsks.value.length
    + pendingGateApprovals.value.length
    + pendingGoalConfirmations.value.length,
)

export interface InboxNavigationBadge {
  readonly text: string
  readonly summary: string
  readonly label: string
}

/** The rail, the phone and both Inbox links share one count. Do not show
 * a cached count when the current session cannot read the inbox. */
export const inboxNavigationBadge = computed<InboxNavigationBadge | null>(() => {
  if (!canAccessMemberWorkspace(authSession.value)) return null
  const pending = inboxPendingCount.value
  const unchecked = inboxUncheckedSources.value.length > 0
  const text = formatInboxBadge(pending, unchecked)
  if (text === null) return null
  const summary = unchecked ? formatInboxPendingCount(pending, true)
    : resolveCopy({ ko: `${pending}건 대기 중`, en: `${pending} pending` })
  return { text, summary, label: `${resolveCopy(NAV_SUBTAB_COPY.inbox)} ${summary}` }
})

export const ALL_HITL_SOURCES: readonly HitlSourceKey[] = ['approvals', 'asks', 'addon_asks', 'gate', 'planning', 'verification']
/** The read behind each list, as the server's notices name it. */
const HITL_SOURCE_READS: Readonly<Record<HitlSourceKey, ServerRead>> = {
  approvals: 'tool_approvals',
  asks: 'keeper_asks',
  addon_asks: 'lane_addon_asks',
  gate: 'gate_queue',
  planning: 'goals',
  verification: 'verification_requests',
}
interface InflightHitlSource {
  readonly controller: AbortController
  readonly epoch: number
  promise: Promise<void>
  dirty: boolean
  dirtyExplicit: boolean
  dirtyFetchImpl: typeof fetch | undefined
  dirtyTimeoutMs: number | undefined
}
const inflightHitlBySource = new Map<HitlSourceKey, InflightHitlSource>()
const hitlIncidentLastSig = new Map<string, string>()
// Event-driven reads skip a rejected source until an explicit retry succeeds
// or the session changes. Other sources retain their own credentials outcome.
const rejectedHitlSources = new Map<HitlSourceKey, number>()
// A list changes on screen only when its own change is announced, so one that
// failed at the transport is owed another read: nothing else would ask again.
const owedHitlRetries = new Map<HitlSourceKey, {
  readonly failedReads: number
  readonly timer: ReturnType<typeof setTimeout>
}>()

function dropOwedHitlRetries(): void {
  for (const { timer } of owedHitlRetries.values()) clearTimeout(timer)
  owedHitlRetries.clear()
}

function abortAllHitlSources(): void {
  dropOwedHitlRetries()
  for (const entry of inflightHitlBySource.values()) {
    entry.dirty = false
    entry.dirtyExplicit = false
    entry.controller.abort()
  }
  inflightHitlBySource.clear()
  hitlLoading.value = false
}

function recordHitlIncidentOnce(
  source: string,
  summary: string,
  detail: string,
): void {
  const sig = `${summary}|${detail}`
  if (hitlIncidentLastSig.get(source) === sig) return
  hitlIncidentLastSig.set(source, sig)
  recordIncident({ severity: 'warn', source, summary, detail })
}

function clearHitlIncident(source: string): void {
  hitlIncidentLastSig.delete(source)
}

function setHitlSourceState(key: HitlSourceKey, state: HitlSourceState): void {
  hitlSourceStatus.value = { ...hitlSourceStatus.peek(), [key]: state }
}

function dropOwedHitlRetry(key: HitlSourceKey): void {
  clearTimeout(owedHitlRetries.get(key)?.timer)
  owedHitlRetries.delete(key)
}

/** The server answered for [key], whatever the answer holds. */
function acceptHitlAnswer(key: HitlSourceKey): void {
  rejectedHitlSources.delete(key)
  dropOwedHitlRetry(key)
}

/** The read of [key] brought no answer. The rows last read stay; a read that may pass next time is owed. */
function recordHitlReadFailure(
  key: HitlSourceKey,
  queue: string,
  error: ApiError,
  startEpoch: number,
  fetchImpl: typeof fetch | undefined,
): void {
  if (error.kind === 'epoch_stale' || error.kind === 'aborted') return
  if (error.kind === 'unauthorized') rejectedHitlSources.set(key, startEpoch)
  setHitlSourceState(key, { kind: 'failed', message: error.message })
  recordHitlIncidentOnce(key, `${queue} unavailable (${error.status ?? error.kind})`, error.message)
  const failedReads = (owedHitlRetries.get(key)?.failedReads ?? 0) + 1
  dropOwedHitlRetry(key)
  if (!error.retryable) return
  const timer = setTimeout(() => {
    void refreshPendingHitl(fetchImpl, { sources: [key] })
  }, transportRetryDelayMs(failedReads))
  owedHitlRetries.set(key, { failedReads, timer })
}

/**
 * Says what became of the last read of the waiting Goals. The Inbox shares it, and a read a person asks for there takes
 * the place of the one the Shell started, so this follows the record of the read and not the Shell's own request.
 * An answer the cache keeps was told when it came: access that is lost returns only with a new session epoch.
 */
function tellAwaitingGoalsRead(recorded: Observed<StoreReadReceipt>): void {
  // The record outlives an access that is lost within the session.
  if (recorded.kind === 'loading' || !canAccessMemberWorkspace(authSession.peek())) return
  if (recorded.kind === 'failed') {
    recordHitlReadFailure('planning', 'Goal confirmation queue', recorded.error, currentSessionEpoch(), undefined)
    return
  }
  acceptHitlAnswer('planning')
  const problem = recorded.kind === 'value'
    ? awaitingGoals.peek().problem
    : recorded.reason ?? '목표 확인 대기열을 읽지 못했습니다'
  if (problem === null) {
    clearHitlIncident('planning')
    setHitlSourceState('planning', { kind: 'ok' })
    return
  }
  setHitlSourceState('planning', { kind: 'failed', message: problem })
  recordHitlIncidentOnce('planning', 'Goal confirmation queue unavailable', problem)
}

resourceCache.observe<StoreReadReceipt>(inboxGoalsRead.key).subscribe(tellAwaitingGoalsRead)

function fetchSingleHitlSource(
  key: HitlSourceKey,
  startEpoch: number,
  workspaceId: string,
  reqOpts: FetchRelaySnapshotOptions,
  isCurrent: () => boolean,
): Promise<void> {
  if (key === 'approvals') {
    const readStartedAt = Date.now()
    return readKeeperToolApprovals(reqOpts).then((approvalsRes) => {
      if (!isCurrent()) return
      batch(() => {
        if (approvalsRes.ok) {
          acceptHitlAnswer('approvals')
          clearHitlIncident('approvals')
          pendingApprovals.value = pendingApprovalsOf(approvalsRes.value, workspaceId)
          if (checkingToolDecisions(startEpoch)) {
            // Recheck superseded any older Shell read. The same result retires
            // stale Inbox actions without treating a missing row as a receipt.
            resourceCache.acceptFrame(INBOX_TOOL_APPROVALS_KEY, startEpoch, inboxToolWaits(approvalsRes.value))
            finishToolReads(startEpoch)
          }
          mutationOutbox.reconcileDomain('approval', 'not_applied', {
            actionKinds: ['tool_approval'],
            readStartedAt,
          })
          setHitlSourceState('approvals', { kind: 'ok' })
        } else {
          if (checkingToolDecisions(startEpoch)) {
            resourceCache.rejectFrame(INBOX_TOOL_APPROVALS_KEY, startEpoch, approvalsRes.error)
          }
          recordHitlReadFailure('approvals', 'Tool approval queue', approvalsRes.error, startEpoch, reqOpts.fetchImpl)
        }
      })
    })
  }
  if (key === 'asks') {
    const readStartedAt = Date.now()
    return readOpenKeeperAsks(reqOpts).then((asksRes) => {
      if (!isCurrent()) return
      batch(() => {
        if (asksRes.ok) {
          acceptHitlAnswer('asks')
          clearHitlIncident('asks')
          pendingAsks.value = asksRes.value.map(({ promptSummary, ...ask }) => ({
            ...ask,
            prompt: promptSummary ?? 'Keeper awaiting operator answer',
            workspaceId,
          }))
          mutationOutbox.reconcileDomain('approval', 'not_applied', {
            actionKinds: ['ask_answer'],
            readStartedAt,
          })
          setHitlSourceState('asks', { kind: 'ok' })
        } else {
          recordHitlReadFailure('asks', 'Keeper asks queue', asksRes.error, startEpoch, reqOpts.fetchImpl)
        }
      })
    })
  }
  if (key === 'addon_asks') {
    return readLaneAddonAsks(reqOpts.noStore ? 'manual' : 'sse', reqOpts).then((read) => {
      if (!isCurrent()) return
      if (read.kind === 'value' && !read.stale) {
        acceptHitlAnswer('addon_asks')
        clearHitlIncident('addon_asks')
        setHitlSourceState('addon_asks', { kind: 'ok' })
      } else if (read.kind === 'failed') {
        recordHitlReadFailure('addon_asks', 'Add-on asks queue', read.error, startEpoch, reqOpts.fetchImpl)
      }
    })
  }
  if (key === 'gate') {
    const readStartedAt = Date.now()
    return readDashboardGateQueue(reqOpts).then((gateRes) => {
      if (!isCurrent()) return
      batch(() => {
        if (gateRes.ok) {
          acceptHitlAnswer('gate')
          const decoded = gateRes.value
          if (!decoded.ok) {
            setHitlSourceState('gate', { kind: 'failed', message: decoded.error })
            recordHitlIncidentOnce(
              'gate',
              decoded.unavailable
                ? 'Channel gate approval queue unavailable'
                : 'Channel gate queue response invalid',
              decoded.error,
            )
            return
          }
          clearHitlIncident('gate')
          mutationOutbox.reconcileDomain('approval', 'not_applied', {
            actionKinds: ['gate_resolve', 'gate_retry'],
            readStartedAt,
          })
          setHitlSourceState('gate', { kind: 'ok' })
          pendingGateApprovals.value = decoded.rows.map((row) => ({
            id: row.id,
            keeper: row.keeper,
            toolName: row.toolName,
            phase: row.phase ?? 'unknown',
            waitsForPerson: row.waitsForPerson,
            pushedToOperator: row.pushedToOperator,
            waitingSec: row.waitingSec,
            requestedAt: row.requestedAt,
            workspaceId,
          }))
        } else {
          recordHitlReadFailure('gate', 'Channel gate queue', gateRes.error, startEpoch, reqOpts.fetchImpl)
        }
      })
    })
  }
  if (key === 'planning') {
    // `tellAwaitingGoalsRead` says what became of it.
    return inboxGoalsRead.refresh('sse', reqOpts.fetchImpl).then(() => undefined)
  }
  return fetchRelayQuery<ShellVerificationRequestsQuery>(shellVerificationRequestsQuery, {}, reqOpts).then((verifRes) => {
    if (!isCurrent()) return
    batch(() => {
      if (verifRes.ok) {
        acceptHitlAnswer('verification')
        const vr = verifRes.value?.verificationRequests
        if (!vr || !Array.isArray(vr.requests as unknown)) {
          const message = '응답에 검증 목록이 없습니다'
          setHitlSourceState('verification', { kind: 'failed', message })
          recordHitlIncidentOnce('verification', 'Verification queue response invalid', message)
          return
        }
        const coverage = readVerificationCoverage(vr)
        const details = formatVerificationCoverageDetails(coverage)
        if (coverage.backlogError) {
          const message = [coverage.backlogError, ...details].join(' · ')
          setHitlSourceState('verification', { kind: 'failed', message })
          recordHitlIncidentOnce('verification', 'Verification backlog read error', message)
          return
        }
        pendingVerifications.value = mapShellPendingVerifications(vr.requests, workspaceId)
        if (coverage.backlogRecovery) {
          const message = [coverage.backlogRecovery, ...details].join(' · ')
          setHitlSourceState('verification', { kind: 'recovered', message })
          recordHitlIncidentOnce('verification', 'Verification backlog recovered', message)
        } else if (details.length > 0) {
          const message = details.join(' · ')
          setHitlSourceState('verification', { kind: 'partial', message })
          recordHitlIncidentOnce('verification', 'Verification backlog partially observed', message)
        } else {
          clearHitlIncident('verification')
          setHitlSourceState('verification', { kind: 'ok' })
        }
      } else {
        recordHitlReadFailure('verification', 'Verification queue', verifRes.error, startEpoch, reqOpts.fetchImpl)
      }
    })
  })
}

/** Settles once [read] has ended and the read of [key] that followed it, if one did, has answered. */
function untilFollowingRead(key: HitlSourceKey, startEpoch: number, read: Promise<void>): Promise<void> {
  return read.catch(() => undefined).then(() => {
    const follow = inflightHitlBySource.get(key)
    return follow && follow.epoch === startEpoch ? follow.promise : undefined
  })
}

function runHitlSource(
  key: HitlSourceKey,
  startEpoch: number,
  workspaceId: string,
  fetchImpl: typeof fetch | undefined,
  timeoutMs: number | undefined,
  mode: 'explicit' | 'scoped' | 'recheck',
): Promise<void> {
  // An unanswered mutation leaves shared GETs in flight. A decision recheck must start
  // after the attempt even when Inbox still holds a read from before it.
  const recheck = mode === 'recheck'
  const existing = inflightHitlBySource.get(key)
  let owed: Pick<InflightHitlSource, 'dirtyExplicit' | 'dirtyFetchImpl' | 'dirtyTimeoutMs'> | undefined
  if (existing) {
    if (!recheck && existing.epoch === startEpoch && !existing.controller.signal.aborted) {
      // Coalesce into one trailing pass instead of aborting the in-flight read
      // mid-transfer (over high-RTT links, abort-and-restart starves slow queues).
      existing.dirty = true
      existing.dirtyExplicit = existing.dirtyExplicit || mode === 'explicit'
      existing.dirtyFetchImpl = fetchImpl
      existing.dirtyTimeoutMs = timeoutMs
      return untilFollowingRead(key, startEpoch, existing.promise)
    }
    // A fresh recheck covers changes already announced. Other replacements may
    // share the dropped request with another reader and still owe a later read.
    if (!recheck && existing.epoch === startEpoch && existing.dirty) {
      owed = {
        dirtyExplicit: existing.dirtyExplicit,
        dirtyFetchImpl: existing.dirtyFetchImpl,
        dirtyTimeoutMs: existing.dirtyTimeoutMs,
      }
    }
    existing.dirty = false
    existing.dirtyExplicit = false
    existing.controller.abort()
    inflightHitlBySource.delete(key)
  }

  clearTimeout(owedHitlRetries.get(key)?.timer)
  const ctrl = new AbortController()
  const entry: InflightHitlSource = {
    controller: ctrl,
    epoch: startEpoch,
    promise: Promise.resolve(),
    dirty: owed !== undefined,
    dirtyExplicit: owed?.dirtyExplicit ?? false,
    dirtyFetchImpl: owed?.dirtyFetchImpl,
    dirtyTimeoutMs: owed?.dirtyTimeoutMs,
  }
  inflightHitlBySource.set(key, entry)
  hitlLoading.value = true

  const checkingDecision = key === 'approvals' && checkingToolDecisions(startEpoch)
  if (checkingDecision) setHitlSourceState('approvals', { kind: 'unread' })

  const isCurrent = (): boolean =>
    inflightHitlBySource.get(key) === entry && isEpochCurrent(startEpoch)
  const reqOpts = {
    fetchImpl,
    signal: ctrl.signal,
    timeoutMs: timeoutMs ?? DEFAULT_GET_TIMEOUT_MS,
    noStore: recheck || checkingDecision || (key === 'addon_asks' && existing !== undefined),
  }

  const job = fetchSingleHitlSource(key, startEpoch, workspaceId, reqOpts, isCurrent).finally(() => {
    if (inflightHitlBySource.get(key) !== entry) return
    inflightHitlBySource.delete(key)
    const shouldRerun =
      entry.dirty
      && isEpochCurrent(startEpoch)
      && canAccessMemberWorkspace(authSession.peek())
      && (entry.dirtyExplicit || rejectedHitlSources.get(key) !== startEpoch)
    if (shouldRerun) {
      void runHitlSource(
        key,
        startEpoch,
        activeWorkspaceId.peek(),
        entry.dirtyFetchImpl,
        entry.dirtyTimeoutMs,
        recheck ? 'recheck' : entry.dirtyExplicit ? 'explicit' : 'scoped',
      )
    } else if (isEpochCurrent(startEpoch)) {
      hitlLoading.value = inflightHitlBySource.size > 0
    }
  })
  entry.promise = job
  // A caller that replaced a read owing a change is answered by the read that follows, as a coalesced caller is.
  return owed === undefined ? job : untilFollowingRead(key, startEpoch, job)
}

/**
 * Call once the server has accepted a decision on a row of one of [keys]. A read
 * that is still out may have sampled the queue before the decision, and applying
 * it would show the decided row again, so it is dropped and read anew. A queue
 * with no read out is left alone: its next read starts after the decision.
 * The read of the waiting Goals is shared, and `goal-confirm.ts` drops it where it is kept.
 */
export function rereadHitlAfterDecision(
  keys: readonly Exclude<HitlSourceKey, 'planning'>[],
  fetchImpl?: typeof fetch,
): void {
  const epoch = currentSessionEpoch()
  for (const key of keys) {
    const existing = inflightHitlBySource.get(key)
    if (!existing || existing.epoch !== epoch) continue
    existing.controller.abort()
    void runHitlSource(key, epoch, activeWorkspaceId.peek(), fetchImpl, undefined, 'scoped')
  }
}

export async function refreshPendingHitl(
  fetchImpl?: typeof fetch,
  opts?: { readonly timeoutMs?: number; readonly sources?: readonly HitlSourceKey[] },
): Promise<void> {
  const startEpoch = currentSessionEpoch()
  const session = authSession.peek()
  const scoped = opts?.sources?.length ? opts.sources : undefined
  const admitted = scoped
    ? scoped.filter(key => rejectedHitlSources.get(key) !== startEpoch)
    : ALL_HITL_SOURCES
  if (scoped && admitted.length === 0 && canAccessMemberWorkspace(session)) return
  if (!canAccessMemberWorkspace(session)) {
    abortAllHitlSources()
    batch(() => {
      hitlLoading.value = false
      pendingApprovals.value = []
      pendingAsks.value = []
      resourceCache.clearKey(LANE_ADDON_ASKS_KEY)
      pendingGateApprovals.value = []
      pendingVerifications.value = []
      hitlSourceStatus.value = DEFAULT_HITL_SOURCE_STATUS
    })
    return
  }
  const mode = scoped === undefined ? 'explicit' : 'scoped'
  const requestedSources = new Set<HitlSourceKey>(admitted)
  const workspaceId = activeWorkspaceId.peek()
  const jobs: Promise<void>[] = []
  for (const key of requestedSources) {
    jobs.push(runHitlSource(key, startEpoch, workspaceId, fetchImpl, opts?.timeoutMs, mode))
  }
  await Promise.all(jobs)
}

/**
 * A person asked to see the waiting lists now. A read still out may be the one that does not answer, and
 * waiting for it would hold the answer until its deadline, so it is dropped and every list is read anew.
 * A list the server refused is read too.
 */
export function readPendingHitlNow(fetchImpl?: typeof fetch): Promise<void> {
  resourceCache.invalidateKey(LANE_ADDON_ASKS_KEY)
  const epoch = currentSessionEpoch()
  for (const entry of inflightHitlBySource.values()) {
    if (entry.epoch === epoch) entry.controller.abort()
  }
  // The read of the waiting Goals is shared, so a new one takes its place where it is kept. The one below joins it.
  if (canAccessMemberWorkspace(authSession.peek())) void inboxGoalsRead.refresh('manual', fetchImpl)
  return refreshPendingHitl(fetchImpl)
}

export function recheckToolApprovals(fetchImpl?: typeof fetch): void {
  if (!canAccessMemberWorkspace(authSession.peek())) return
  void runHitlSource('approvals', currentSessionEpoch(), activeWorkspaceId.peek(), fetchImpl, undefined, 'recheck')
}

type ToolDecisionResult =
  | { readonly ok: true; readonly message: string; readonly settled: boolean }
  | { readonly ok: false; readonly message: string; readonly tone: 'warning' | 'error'; readonly rechecking?: boolean }

export function submitFastToolApproval(item: PendingApprovalItem, decision: 'approve' | 'deny', fetchImpl?: typeof fetch) {
  return submitToolDecision(item, decision, 'shell', fetchImpl)
}

export function submitInboxToolApproval(item: ToolApprovalWait, decision: 'approve' | 'deny') {
  return submitToolDecision({ ...item, workspaceId: activeWorkspaceId.peek() }, decision, 'inbox')
}

type ToolRequest = Pick<PendingApprovalItem,
  'keeper' | 'workspaceId' | 'approvalId' | 'toolCallId' | 'revision' | 'tool' | 'viewerCanAnswer'>

async function submitToolDecision(
  item: ToolRequest,
  decision: 'approve' | 'deny',
  source: 'inbox' | 'shell',
  fetchImpl?: typeof fetch,
): Promise<ToolDecisionResult> {
  if (!item.viewerCanAnswer) return { ok: false, message: KEEPER_ANSWER_LOCKED, tone: 'error' }
  const target = toolDecisionTarget(item)
  const sameRequest = matchesToolDecision(item.workspaceId, target)
  const current = pendingApprovals.peek().find(sameRequest)
  // The Inbox reads its own queue. The strip and chat must still be showing an answerable Shell row.
  if (item.workspaceId !== activeWorkspaceId.peek() || (source === 'shell' && !current)
      || toolDecisionPhase(item) === 'rechecking' || current?.viewerCanAnswer === false) {
    return { ok: false, message: '목록에서 승인 요청을 다시 확인하세요.', tone: 'warning' }
  }
  const startEpoch = currentSessionEpoch()
  if (!beginInboxDecision(startEpoch, target)) {
    return { ok: false, message: '결정 응답을 기다리는 중입니다.', tone: 'warning' }
  }
  try {
    const body = {
      name: item.keeper,
      tool_call_id: item.toolCallId,
      approval_id: item.approvalId,
      decision,
    }
    const res = await runOutboxMutation<Record<string, unknown>>(
      {
        domain: 'approval',
        actionKind: 'tool_approval',
        targetId: target,
        expectedRevision: item.revision,
        payload: body,
        classifySuccess: (value) =>
          isRecord(value) && (value.settled === true || value.remembered === true)
            ? 'confirmed'
            : {
                kind: 'reconciling',
                error: {
                  ...decodeFailed('결정 접수를 확인하지 못했습니다.'),
                  code: 'unconfirmed_tool_receipt',
                },
              },
        classifyError: (error) => (mayBeDecided(error) || error.kind === 'aborted' ? 'reconciling' : 'rejected'),
      },
      () =>
        apiMutate<Record<string, unknown>>(
          'POST',
          '/api/v1/keepers/tool-approval',
          body,
          { fetchImpl, timeoutMs: DEFAULT_POST_TIMEOUT_MS },
        ),
    )
    if (!isEpochCurrent(startEpoch)) {
      return { ok: false, message: '세션 또는 작업 공간이 변경되어 요청이 취소되었습니다.', tone: 'error' }
    }
    const receipt = res.ok && isRecord(res.value) ? res.value : null
    const settled = receipt?.settled === true
    const remembered = receipt?.remembered === true
    if (!settled && !remembered) {
      const label = decision === 'approve' ? '승인' : '거절'
      const error = res.ok ? decodeFailed('결정 접수를 확인하지 못했습니다.') : res.error
      const unconfirmedReceipt = res.ok || error.code === 'unconfirmed_tool_receipt'
      const unconfirmed = unconfirmedReceipt || mayBeDecided(error)
      const message = unconfirmedReceipt && source === 'inbox'
        ? item.keeper + ' / ' + item.tool + ' · 결정 접수를 확인하지 못했습니다.'
        : decisionFailureText(label, error)
      recordIncident({
        severity: unconfirmed ? 'warn' : 'error',
        source: 'approvals',
        summary: `${label} ${unconfirmed ? '미확인' : '실패'} (${item.keeper}/${item.tool || item.approvalId})`,
        detail: message,
      })
      if (unconfirmed) batch(() => {
        awaitToolRead(startEpoch, target)
        recheckToolApprovals(fetchImpl)
      })
      return { ok: false, message, tone: unconfirmed ? 'warning' : 'error', rechecking: unconfirmed }
    }
    batch(() => {
      pendingApprovals.value = pendingApprovals.peek().filter(row => !sameRequest(row))
      rereadHitlAfterDecision(['approvals'], fetchImpl)
      resourceCache.invalidateTopic('tool_approval')
      resourceCache.invalidateKey(INBOX_TOOL_APPROVALS_KEY)
      deliverInboxReceipt(startEpoch, target, source)
      if (source === 'shell') pushShellToast(
        settled
          ? `${item.keeper} · ${item.tool || item.approvalId} ${decision === 'approve' ? '승인 완료' : '거절 완료'}`
          : `${item.keeper} · ${item.tool || item.approvalId} · 같은 호출 재시도 시 적용할 결정으로 저장했습니다.`,
        decision === 'approve' ? 'success' : 'warning',
      )
    })
    return { ok: true, message: 'ok', settled }
  } finally {
    endInboxDecision(startEpoch, target)
  }
}

// ── Shell Toast Notifications ───────────────────────────────────────────

export type ShellToastTone = 'success' | 'warning' | 'error' | 'info'
export type ShellToastPauseReason = 'hover' | 'focus'

interface ShellToastAction {
  readonly label: string
  readonly run: () => void
}

export interface ShellToast {
  readonly id: number
  readonly epoch: number
  readonly message: string
  readonly tone: ShellToastTone
  readonly action?: ShellToastAction
}

interface ShellToastTimer {
  remainingMs: number
  startedAt: number
  timerId: ReturnType<typeof setTimeout> | null
  readonly pauseReasons: Set<ShellToastPauseReason>
}

let toastSeq = 0
const toastsSignal = signal<readonly ShellToast[]>([])
const shellToastTimers = new Map<number, ShellToastTimer>()
export const shellToasts: ReadonlySignal<readonly ShellToast[]> = toastsSignal

function clearShellToastTimer(id: number): void {
  const timer = shellToastTimers.get(id)
  if (!timer) return
  if (timer.timerId !== null) {
    clearTimeout(timer.timerId)
  }
  shellToastTimers.delete(id)
}

function scheduleShellToastDismiss(id: number, ms: number): void {
  const existing = shellToastTimers.get(id)
  if (existing && existing.timerId !== null) {
    clearTimeout(existing.timerId)
  }
  const pauseReasons = existing ? existing.pauseReasons : new Set<ShellToastPauseReason>()
  const timerId = setTimeout(() => dismissShellToast(id), ms)
  shellToastTimers.set(id, {
    remainingMs: ms,
    startedAt: Date.now(),
    timerId,
    pauseReasons,
  })
}

export function pauseShellToastTimer(id: number, reason: ShellToastPauseReason = 'focus'): void {
  const timer = shellToastTimers.get(id)
  if (!timer) return
  const wasPaused = timer.pauseReasons.size > 0
  timer.pauseReasons.add(reason)
  if (wasPaused) return
  if (timer.timerId !== null) {
    clearTimeout(timer.timerId)
    timer.timerId = null
  }
  const elapsed = Math.max(0, Date.now() - timer.startedAt)
  timer.remainingMs = Math.max(0, timer.remainingMs - elapsed)
  timer.startedAt = 0
}

export function resumeShellToastTimer(id: number, reason: ShellToastPauseReason = 'focus'): void {
  const timer = shellToastTimers.get(id)
  if (!timer) return
  timer.pauseReasons.delete(reason)
  if (timer.pauseReasons.size > 0 || timer.timerId !== null) return
  if (timer.remainingMs <= 0) {
    dismissShellToast(id)
    return
  }
  scheduleShellToastDismiss(id, timer.remainingMs)
}

export function pushShellToast(
  message: string,
  tone: ShellToastTone = 'info',
  durationMs = 4000,
  action?: ShellToastAction,
): number {
  const id = ++toastSeq
  const combined = [...toastsSignal.peek(), { id, epoch: currentSessionEpoch(), message, tone, action }]
  const evictedCount = Math.max(0, combined.length - MAX_TOASTS)
  for (let i = 0; i < evictedCount; i += 1) {
    clearShellToastTimer(combined[i]!.id)
  }
  toastsSignal.value = combined.slice(-MAX_TOASTS)
  if (durationMs > 0) {
    scheduleShellToastDismiss(id, durationMs)
  }
  return id
}

export function dismissShellToast(id: number): void {
  clearShellToastTimer(id)
  toastsSignal.value = toastsSignal.peek().filter((t) => t.id !== id)
}

function clearShellToasts(keepEpoch?: number): void {
  // A subscriber that saw the change first may already have reported
  // a write whose outcome cannot be confirmed in the new session.
  const kept: ShellToast[] = []
  for (const item of toastsSignal.peek()) {
    if (item.epoch === keepEpoch) kept.push(item)
    else clearShellToastTimer(item.id)
  }
  if (kept.length !== toastsSignal.peek().length) toastsSignal.value = kept
}

// ── Observer / Epoch Reactive Bridge ────────────────────────────────────

export function installShellObservers(fetchImpl?: typeof fetch): () => void {
  const stopHostDiskObservation = installHostDiskObservation(fetchImpl)
  const stopAddonAsks = watchAddonAsks(fetchImpl)
  const unsubResync = subscribeObserverResync((reason) => {
    recordIncident({
      severity: 'warn',
      source: 'observer',
      summary: `Observer stream gap: ${reason}`,
      detail: 'Live event sequence gap detected; snapshot resync recommended.',
    })
  })

  const unknownNames = new Set<string>()
  const unsubUnknownNames = subscribeObserverFrames((frame) => {
    const notice = readNotice(frame.data)
    if (notice.kind !== 'unknown_name' || unknownNames.has(notice.name)) return
    unknownNames.add(notice.name)
    recordIncident({
      severity: 'warn',
      source: 'observer',
      summary: `Observer notice with an unknown name: ${notice.name}`,
      detail: '서버와 이 화면의 빌드가 다릅니다. 페이지를 다시 불러오세요. 그때까지는 이 알림이 올 때마다 목록을 모두 다시 읽습니다.',
    })
  })

  let hitlDebounceTimer: ReturnType<typeof setTimeout> | null = null
  const pendingHitlSources = new Set<HitlSourceKey>()
  const stopFollowingHitl = followReads(Object.values(HITL_SOURCE_READS), (due, cause) => {
    if (cause === 'maybe_behind') {
      if (canAccessMemberWorkspace(authSession.peek())) void refreshPendingHitl(fetchImpl)
      return
    }
    // A name this build does not know marks no cached answer, so the one kept here is marked.
    if (due.includes(HITL_SOURCE_READS.planning)) inboxGoalsRead.invalidate()
    for (const source of ALL_HITL_SOURCES) {
      if (due.includes(HITL_SOURCE_READS[source])) pendingHitlSources.add(source)
    }
    if (hitlDebounceTimer) return
    hitlDebounceTimer = setTimeout(() => {
      hitlDebounceTimer = null
      const sources = Array.from(pendingHitlSources)
      pendingHitlSources.clear()
      void refreshPendingHitl(fetchImpl, { sources })
    }, 350)
  })

  let lastEpoch = sessionEpoch.peek()
  const unsubEpoch = sessionEpoch.subscribe((epoch) => {
    if (epoch === lastEpoch) return
    lastEpoch = epoch
    // An epoch change means sign-out/rotation/observer state changed; the
    // credential may now be valid, so release the suppression mark.
    rejectedHitlSources.clear()
    if (hitlDebounceTimer) {
      clearTimeout(hitlDebounceTimer)
      hitlDebounceTimer = null
    }
    abortAllHitlSources()
    hitlIncidentLastSig.clear()
    batch(() => {
      const overlay = activeOverlay.peek()
      if (overlay?.kind === 'inspect' && overlay.epoch !== epoch) activeOverlay.value = null
      // A toast can name a private item and carry a button for that item.
      clearShellToasts(epoch)
      inboxDecisions.value = null
      pendingApprovals.value = []
      pendingAsks.value = []
      resourceCache.clearKey(LANE_ADDON_ASKS_KEY)
      pendingGateApprovals.value = []
      pendingVerifications.value = []
      hitlSourceStatus.value = DEFAULT_HITL_SOURCE_STATUS
    })
    if (canAccessMemberWorkspace(authSession.peek())) {
      void refreshPendingHitl(fetchImpl)
    }
  })

  const unsubAuth = authSession.subscribe((session) => {
    if (!canAccessMemberWorkspace(session)) {
      batch(() => {
        if (activeOverlay.peek()?.kind === 'queue_context') activeOverlay.value = null
        pendingApprovals.value = []
        pendingAsks.value = []
        resourceCache.clearKey(LANE_ADDON_ASKS_KEY)
        pendingGateApprovals.value = []
        pendingVerifications.value = []
        hitlSourceStatus.value = DEFAULT_HITL_SOURCE_STATUS
      })
    }
  })

  // Observe epoch and access together so a batched credential change starts
  // one member probe, and repeated shell failures preserve the public reading.
  const buildScope = computed(() => ({
    epoch: sessionEpoch.value,
    canRead: canAccessMemberWorkspace(authSession.value),
  }))
  let previousBuildScope = buildScope.peek()
  if (!previousBuildScope.canRead) clearBuildConnectionInfo()
  const unsubBuildScope = buildScope.subscribe((scope) => {
    const epochChanged = scope.epoch !== previousBuildScope.epoch
    if (!epochChanged && scope.canRead === previousBuildScope.canRead) return
    previousBuildScope = scope
    if (epochChanged || !scope.canRead) clearBuildConnectionInfo()
    if (scope.canRead) void probeBuildConnectionInfo()
  })

  // A server that comes back can be another build. The top bar shows the difference only once it is known.
  let instance = observerSseInstanceId.peek()
  const unsubInstance = observerSseInstanceId.subscribe((next) => {
    if (next === null || next === instance) return
    const cameBack = instance !== null
    instance = next
    if (cameBack && buildScope.peek().canRead) void probeBuildConnectionInfo({ force: true })
  })

  return () => {
    stopHostDiskObservation()
    stopAddonAsks()
    unsubResync()
    unsubUnknownNames()
    stopFollowingHitl()
    unsubEpoch()
    unsubAuth()
    unsubBuildScope()
    unsubInstance()
    if (hitlDebounceTimer) {
      clearTimeout(hitlDebounceTimer)
      hitlDebounceTimer = null
    }
    dropOwedHitlRetries()
  }
}

export function resetShellStateForTests(): void {
  abortAllHitlSources()
  hitlIncidentLastSig.clear()
  rejectedHitlSources.clear()
  batch(() => {
    viewportWidth.value = 1440
    viewportHeight.value = 900
    screenShortSide.value = null
    keeperBarSlot.value = null
    railPreferredExpanded.value = true
    railExpandedInNarrow.value = false
    activeOverlay.value = null
    commandPaletteOpen.value = false
    commandPaletteMounted.value = false
    shortcutHelpOpen.value = false
    shortcutHelpMounted.value = false
    connectionPanelOpen.value = false
    mobileMoreOpen.value = false
    incidentsSignal.value = []
    clearShellNotifications()
    pendingApprovals.value = []
    pendingAsks.value = []
    resourceCache.clearKey(LANE_ADDON_ASKS_KEY)
    visibleInboxAsk.value = null
    lastInboxRequest.value = null
    inboxDecisions.value = null
    asksOnStage.value = null
    askProgress.value = null
    recordedAsks.value = new Set()
    pendingGateApprovals.value = []
    pendingVerifications.value = []
    hitlSourceStatus.value = DEFAULT_HITL_SOURCE_STATUS
    hitlLoading.value = false
    hostDiskReading.value = null
    clearShellToasts()
    clearBuildConnectionInfo()
  })
}
