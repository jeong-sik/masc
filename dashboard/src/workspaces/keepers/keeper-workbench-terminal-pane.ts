/**
 * Dual-Mode Docked Sandbox Terminal Pane (`sandbox_pty`) for the Keepers
 * 4-Preset Docking Workbench.
 *
 * - Default mode is strictly **read-only SSE** (`KeeperSandboxTerminal`) against
 *   `GET /api/v1/dashboard/execute-output/:keeper`, connected ONLY when
 *   `streamMode === 'live'`. On `shared_snapshot`, `paused_hidden`, or
 *   `disconnected`, SSE is paused/aborted cleanly with an honest status notice
 *   and click-to-promote action so `WORKBENCH_LIVE_STREAM_CAP = 2` (backing off
 *   to `1` on `view-stream-slot` or mobile) never starves Observer SSE or
 *   approvals.
 * - Interactive xterm PTY (`watch -> review -> shell` state machine mirroring
 *   `workspace-terminal.ts`) requires:
 *     1. Admin session (`canAccessAdmin`) on an Operator Keeper (non read-only),
 *     2. Managed running Firecracker guest from `GET /api/v1/infra/sandboxes/workspace-pool`
 *        with `operator_console === true`, non-empty `generation`, and current `revision`,
 *     3. Explicit operator confirmation (`이 VM에서 입력 허용`),
 *     4. Lazy dynamic `import('../infra/workspace-pty')` ONLY AFTER confirmation.
 * - Immediate backend PTY/FD teardown: disposes `Connection` (closing WebSocket
 *   so the server cancels `Eio.Switch.run` immediately) on pane kind switch,
 *   unpin/clear, Keeper change, unmount, `pagehide`, `sessionEpoch` / account /
 *   permission change, or worker/generation/revision drift.
 * - Terminal host carries `.fc-pty` + `data-shortcut-terminal="true"` (and
 *   xterm's `.xterm` subtree) so `shortcut-dispatcher.ts` keeps `'terminal'`
 *   priority above `'workspace'` (`Alt+1..4`) and `'global'` (`⌘K`).
 */

import { RefreshCw, Terminal } from 'lucide-react'
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import {
  authSession,
  canAccessAdmin,
  currentSessionEpoch,
  isEpochCurrent,
  isSharedWorkspaceReadOnly,
  sessionEpoch,
  type AuthSession,
} from '../../core/auth'
import { accessLost, apiGetV2 } from '../../core/transport'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'
import { isRecord } from '../../lib/type-guards'
import type { Connection, Target, TerminalStatus } from '../infra/workspace-pty'
import { canAccessKeeperSandbox, isPersonKeeper, sessionAccountId } from './keeper-access'
import { KeeperSandboxTerminal } from './keeper-sandbox-terminal'
import type { SlotStreamMode } from './keeper-workbench-stream-budget'
import type { KeeperOwnership, KeeperRosterItem } from './types'
import './keeper-workbench-terminal-pane.css'

const WORKSPACE_POOL_PATH = '/api/v1/infra/sandboxes/workspace-pool'
const POOL_DRIFT_POLL_MS = 6_000
const POOL_PROBE_POLL_MS = 1_000

const SPECIAL_KEYS = [
  ['Ctrl+C', '\x03'],
  ['Tab', '\t'],
  ['Esc', '\x1b'],
  ['Enter', '\r'],
] as const

const VALID_POOL_SELECTIONS: ReadonlySet<string> = new Set([
  'empty',
  'disabled',
  'default',
  'manual',
  'operator',
])

const VALID_NON_RUNNING_WORKER_STATES: ReadonlySet<string> = new Set([
  'linux',
  'unsupported',
  'lima_missing',
  'lima_version',
  'unavailable',
  'operator',
  'empty',
  'missing',
  'incomplete',
  'stopped',
  'transition',
])

const DRIFTED_WORKER_STATES: ReadonlySet<string> = new Set([
  'stopped',
  'empty',
  'missing',
  'incomplete',
  'operator',
  'unsupported',
  'linux',
  'lima_missing',
  'lima_version',
])

export type TerminalPaneScreen = 'watch' | 'review' | 'shell'

export interface DockedPoolGuest {
  readonly keeper: string
  readonly state: 'running' | 'stopped'
  readonly id: string | null
  readonly generation: string | null
  readonly users: number | null
  readonly operatorConsole: boolean
  readonly terminal: boolean
}

export interface DockedPoolWorker {
  readonly state: string
  readonly name: string | null
  readonly managed: boolean
  readonly workerCurrent: boolean
  readonly shimSource: string | null
  readonly schedulerStopping: boolean
  readonly guests: readonly DockedPoolGuest[] | null
}

export interface DockedPoolSnapshot {
  readonly selection: string
  readonly revision: string
  readonly terminalRevision: string | null
  readonly source: string | null
  readonly observedAt: number | null
  readonly refreshing: boolean
  readonly operationRunning: boolean
  readonly worker: DockedPoolWorker | null
}

export type DockedPtyAvailability =
  | { readonly kind: 'ready'; readonly target: Target; readonly guestId: string | null }
  | {
      readonly kind: 'blocked'
      readonly reason: string
      readonly target: Target | null
      readonly guestId: string | null
    }

export interface WorkspacePtyModule {
  readonly attach: (
    host: HTMLElement,
    target: Target,
    update: (status: TerminalStatus) => void,
  ) => Connection
}

const defaultLoadWorkspacePty = (): Promise<WorkspacePtyModule> => import('../infra/workspace-pty')

export function canAdminOperatorPty(
  ownership: KeeperOwnership | undefined,
  session: AuthSession,
): boolean {
  return (
    canAccessAdmin(session)
    && !isSharedWorkspaceReadOnly(session)
    && ownership?.kind === 'operator'
  )
}

function decodeGuestRow(raw: unknown): DockedPoolGuest {
  if (!isRecord(raw)) throw new Error('workspace-pool guest must be an object')
  const keeper = asNonEmptyString(raw.keeper)
  if (!keeper) throw new Error('workspace-pool guest missing keeper')
  if (raw.state !== 'running' && raw.state !== 'stopped') {
    throw new Error('workspace-pool guest has invalid state')
  }
  const id = raw.id === undefined ? null : asNonEmptyString(raw.id)
  if (raw.id !== undefined && id === null) throw new Error('workspace-pool guest has invalid id')
  const generation = raw.generation === undefined ? null : asNonEmptyString(raw.generation)
  if (raw.generation !== undefined && generation === null) {
    throw new Error('workspace-pool guest has invalid generation')
  }
  let users: number | null = null
  if (raw.users !== undefined) {
    if (typeof raw.users !== 'number' || !Number.isInteger(raw.users) || raw.users < 0) {
      throw new Error('workspace-pool guest has invalid users')
    }
    users = raw.users
  }
  if (raw.operator_console !== undefined && typeof raw.operator_console !== 'boolean') {
    throw new Error('workspace-pool guest has invalid operator_console')
  }
  if (raw.terminal !== undefined && typeof raw.terminal !== 'boolean') {
    throw new Error('workspace-pool guest has invalid terminal flag')
  }
  return {
    keeper,
    state: raw.state,
    id,
    generation,
    users,
    operatorConsole: raw.operator_console === true,
    terminal: raw.terminal === true,
  }
}

/**
 * Strict decoder (`strict_parse_no_default`) for `GET /api/v1/infra/sandboxes/workspace-pool`.
 * Malformed or unknown payloads throw so `apiGetV2` fails closed.
 */
export function decodeDockedWorkspacePool(raw: unknown): DockedPoolSnapshot {
  if (!isRecord(raw)) throw new Error('workspace-pool snapshot must be an object')
  const selection = asNonEmptyString(raw.selection)
  if (!selection || !VALID_POOL_SELECTIONS.has(selection)) {
    throw new Error('workspace-pool snapshot has invalid selection')
  }
  const revision = asNonEmptyString(raw.revision)
  if (!revision) throw new Error('workspace-pool snapshot missing revision')

  const terminalRevision =
    raw.terminal_revision === undefined ? null : asNonEmptyString(raw.terminal_revision)
  if (raw.terminal_revision !== undefined && terminalRevision === null) {
    throw new Error('workspace-pool snapshot has invalid terminal_revision')
  }

  let source: string | null = null
  if (raw.source !== null) {
    source = asNonEmptyString(raw.source)
    if (source === null) throw new Error('workspace-pool snapshot has invalid source')
  }

  let observedAt: number | null = null
  if (raw.observed_at !== null) {
    observedAt = asFiniteNumber(raw.observed_at)
    if (observedAt === null) throw new Error('workspace-pool snapshot has invalid observed_at')
  }

  if (typeof raw.refreshing !== 'boolean') {
    throw new Error('workspace-pool snapshot missing refreshing boolean')
  }

  let operationRunning = false
  if (raw.operation !== null) {
    if (!isRecord(raw.operation)) throw new Error('workspace-pool operation must be an object')
    if (
      raw.operation.phase !== 'running'
      && raw.operation.phase !== 'succeeded'
      && raw.operation.phase !== 'failed'
    ) {
      throw new Error('workspace-pool operation has invalid phase')
    }
    operationRunning = raw.operation.phase === 'running'
  }

  let worker: DockedPoolWorker | null = null
  if (raw.worker !== null) {
    if (!isRecord(raw.worker)) throw new Error('workspace-pool worker must be an object')
    const state = asNonEmptyString(raw.worker.state)
    if (!state) throw new Error('workspace-pool worker missing state')
    if (state === 'running') {
      const name = asNonEmptyString(raw.worker.name)
      if (!name) throw new Error('running workspace-pool worker missing name')
      const managed = typeof raw.worker.local_shim === 'boolean'
      if (!isRecord(raw.worker.usage)) {
        throw new Error('running workspace-pool worker missing usage')
      }
      const usage = raw.worker.usage
      const shimSource = asNonEmptyString(usage.shim_source)
      if (!shimSource) throw new Error('running workspace-pool worker missing shim_source')
      if (usage.worker_current !== undefined && typeof usage.worker_current !== 'boolean') {
        throw new Error('running workspace-pool worker has invalid worker_current')
      }
      const schedulerStopping =
        isRecord(usage.scheduler)
        && isRecord(usage.scheduler.capacity)
        && usage.scheduler.capacity.stopping === true
      let guests: readonly DockedPoolGuest[] | null = null
      if (usage.guests !== null) {
        if (!Array.isArray(usage.guests)) {
          throw new Error('running workspace-pool worker guests must be array or null')
        }
        guests = usage.guests.map(decodeGuestRow)
      }
      worker = {
        state,
        name,
        managed,
        workerCurrent: usage.worker_current === true,
        shimSource,
        schedulerStopping,
        guests,
      }
    } else if (VALID_NON_RUNNING_WORKER_STATES.has(state)) {
      worker = {
        state,
        name: asNonEmptyString(raw.worker.name),
        managed: typeof raw.worker.local_shim === 'boolean',
        workerCurrent: false,
        shimSource: null,
        schedulerStopping: false,
        guests: null,
      }
    } else {
      throw new Error(`unknown workspace-pool worker state: ${state}`)
    }
  }

  return {
    selection,
    revision,
    terminalRevision,
    source,
    observedAt,
    refreshing: raw.refreshing,
    operationRunning,
    worker,
  }
}

export function evaluateDockedPtyAvailability(
  keeperName: string,
  snapshot: DockedPoolSnapshot,
  endedAt: number | null,
): DockedPtyAvailability {
  const worker = snapshot.worker
  if (snapshot.refreshing && worker === null) {
    return {
      kind: 'blocked',
      reason: '워커 상태를 확인하고 있습니다.',
      target: null,
      guestId: null,
    }
  }
  if (!worker || worker.state !== 'running' || !worker.managed || worker.name === null) {
    return {
      kind: 'blocked',
      reason: '실행 중인 관리 Firecracker 워커가 없습니다.',
      target: null,
      guestId: null,
    }
  }
  if (snapshot.operationRunning) {
    return {
      kind: 'blocked',
      reason: '워커 상태를 다시 확인한 뒤 직접 입력할 수 있습니다.',
      target: null,
      guestId: null,
    }
  }
  if (worker.guests === null) {
    return {
      kind: 'blocked',
      reason: '실행 중인 VM 목록을 확인할 수 없습니다.',
      target: null,
      guestId: null,
    }
  }
  const guest = worker.guests.find((g) => g.keeper === keeperName && g.state === 'running') ?? null
  if (!guest) {
    return {
      kind: 'blocked',
      reason: '이 Keeper의 실행 중인 관리 VM이 없습니다.',
      target: null,
      guestId: null,
    }
  }
  if (!guest.operatorConsole) {
    return {
      kind: 'blocked',
      reason: '이 VM의 운영자 터미널이 허용되지 않았습니다.',
      target: null,
      guestId: guest.id,
    }
  }
  if (!guest.generation) {
    return {
      kind: 'blocked',
      reason: '이 VM의 세대 식별자를 확인할 수 없습니다.',
      target: null,
      guestId: guest.id,
    }
  }

  const target: Target = {
    keeper: keeperName,
    worker: worker.name,
    generation: guest.generation,
    revision: snapshot.terminalRevision ?? snapshot.revision,
  }

  if (!snapshot.source || !worker.workerCurrent || worker.shimSource !== snapshot.source) {
    return {
      kind: 'blocked',
      reason: '관리 워커 설정에서 서비스와 게스트 버전을 확인하세요.',
      target,
      guestId: guest.id,
    }
  }
  if (worker.schedulerStopping || guest.users === null) {
    return {
      kind: 'blocked',
      reason: '이 VM의 연결 가능 여부가 확인되지 않았습니다.',
      target,
      guestId: guest.id,
    }
  }
  if (guest.terminal && endedAt !== null && endedAt === snapshot.observedAt) {
    return {
      kind: 'blocked',
      reason: '연결 종료 후 워커 상태를 다시 확인하고 있습니다.',
      target,
      guestId: guest.id,
    }
  }
  if (guest.terminal) {
    return {
      kind: 'blocked',
      reason: '최근 측정에서 이 VM의 운영자 터미널이 사용 중이었습니다.',
      target,
      guestId: guest.id,
    }
  }

  return { kind: 'ready', target, guestId: guest.id }
}

/**
 * Loss of a measurement (`worker === null`, `worker.state === 'unavailable'`,
 * or an omitted guest row during `verify` / `probe`) cannot establish that a
 * pinned VM ended. Disconnect ONLY on explicit contradicting facts matching
 * `infra/workspace-terminal.ts` (`revision` mismatch, non-running/stopped
 * worker state, worker name mismatch, explicit stopped row for the pinned
 * generation, newer running generation, or `operator_console: false`).
 */
export function hasTerminalTargetDrifted(target: Target, snapshot: DockedPoolSnapshot): boolean {
  const revision = snapshot.terminalRevision ?? snapshot.revision
  if (revision !== target.revision) return true
  const worker = snapshot.worker
  if (worker === null) return false
  if (DRIFTED_WORKER_STATES.has(worker.state)) return true
  if (worker.state === 'running') {
    if (!worker.managed || worker.name !== target.worker) return true
    if (worker.guests !== null) {
      if (worker.guests.some((g) => g.generation === target.generation && g.state === 'stopped')) {
        return true
      }
      const current = worker.guests.find((g) => g.keeper === target.keeper && g.state === 'running')
      if (current) {
        if (current.generation !== null && current.generation !== target.generation) return true
        if (!current.operatorConsole) return true
      }
    }
  }
  return false
}

function pausedStreamCopy(streamMode: SlotStreamMode): string | null {
  switch (streamMode) {
    case 'live':
      return null
    case 'shared_snapshot':
      return '동시 스트림 상한 보호를 위해 실시간 출력 스트림이 일시정지되었습니다.'
    case 'paused_hidden':
      return '브라우저 탭이 비활성화되어 실시간 출력 스트림이 일시정지되었습니다.'
    case 'disconnected':
      return 'Observer 연결이 끊겨 실시간 출력 스트림을 일시정지했습니다.'
  }
}

interface DockedPtyShellProps {
  readonly target: Target
  readonly guestId: string | null
  readonly ownership: KeeperOwnership | undefined
  readonly loadWorkspacePty: () => Promise<WorkspacePtyModule>
  readonly onLeave: () => void
  readonly onTeardown: (reason: string) => void
}

function DockedPtyShell({
  target,
  guestId,
  ownership,
  loadWorkspacePty,
  onLeave,
  onTeardown,
}: DockedPtyShellProps) {
  const shellRef = useRef<HTMLDivElement>(null)
  const hostRef = useRef<HTMLDivElement>(null)
  const finishRef = useRef<HTMLButtonElement>(null)
  const channelRef = useRef<Connection | null>(null)
  const ownershipRef = useRef(ownership)
  ownershipRef.current = ownership
  const onTeardownRef = useRef(onTeardown)
  onTeardownRef.current = onTeardown

  const [status, setStatus] = useState<TerminalStatus>({ kind: 'connecting' })

  // Mirror `infra/workspace-terminal.ts`: on phone browsers the software keyboard
  // can cover the layout viewport, so expose visualViewport height for PTY sizing.
  useLayoutEffect(() => {
    const visible = typeof window !== 'undefined' ? window.visualViewport : null
    const root = shellRef.current
    if (!visible || !root) return undefined
    const fit = () => {
      if (visible.scale !== 1) return
      root.style.setProperty('--kp-wb-pty-vh', `${visible.height}px`)
    }
    fit()
    visible.addEventListener('resize', fit)
    visible.addEventListener('scroll', fit)
    return () => {
      visible.removeEventListener('resize', fit)
      visible.removeEventListener('scroll', fit)
    }
  }, [])

  useLayoutEffect(() => {
    const startEpoch = currentSessionEpoch()
    const startAccountId = sessionAccountId(authSession.peek())
    let active = true

    const disposeNow = () => {
      active = false
      const conn = channelRef.current
      if (conn !== null) {
        channelRef.current = null
        conn.dispose()
      }
    }

    const onPageHide = () => {
      disposeNow()
      setStatus({ kind: 'closed', reason: '화면을 벗어나 연결을 닫았습니다.' })
    }

    const unsubEpoch = sessionEpoch.subscribe((nextEpoch) => {
      if (nextEpoch !== startEpoch) {
        disposeNow()
        onTeardownRef.current('세션이 변경되어 터미널 연결을 종료했습니다.')
      }
    })

    const unsubAuth = authSession.subscribe((nextSession) => {
      const nextAccountId = sessionAccountId(nextSession)
      if (
        !canAdminOperatorPty(ownershipRef.current, nextSession)
        || nextAccountId !== startAccountId
      ) {
        disposeNow()
        onTeardownRef.current(
          nextAccountId !== startAccountId
            ? '계정이 변경되어 터미널 연결을 종료했습니다.'
            : '관리자 권한이 변경되어 터미널 연결을 종료했습니다.',
        )
      }
    })

    window.addEventListener('pagehide', onPageHide)

    void loadWorkspacePty()
      .then(({ attach }) => {
        const curSession = authSession.peek()
        if (
          !active
          || !hostRef.current
          || !isEpochCurrent(startEpoch)
          || sessionAccountId(curSession) !== startAccountId
          || !canAdminOperatorPty(ownershipRef.current, curSession)
        ) {
          return
        }
        channelRef.current = attach(hostRef.current, target, (nextStatus) => {
          if (active) setStatus(nextStatus)
        })
      })
      .catch(() => {
        if (active) {
          setStatus({
            kind: 'closed',
            reason: '터미널을 열 수 없습니다. 화면을 새로고침한 뒤 다시 확인하세요.',
          })
        }
      })

    return () => {
      window.removeEventListener('pagehide', onPageHide)
      unsubEpoch()
      unsubAuth()
      disposeNow()
    }
  }, [target, loadWorkspacePty])

  useEffect(() => {
    if (status.kind === 'closed') {
      finishRef.current?.focus()
    }
  }, [status.kind])

  const ready = status.kind === 'ready'

  return html`
    <div ref=${shellRef} className="kp-wb-term-shell" data-testid="workbench-pty-shell">
      <div className="kp-wb-term-bar" data-testid="workbench-pty-target-bar">
        <div className="kp-wb-term-bar-left">
          <span
            className="kp-wb-term-mode"
            data-active=${ready}
            data-tone=${status.kind === 'closed' ? 'warn' : ready ? undefined : 'info'}
            role="status"
            data-testid="workbench-pty-shell-status"
          >
            ${ready
              ? '직접 입력 중'
              : status.kind === 'connecting'
                ? '선택한 VM에 연결 중…'
                : '입력 연결 종료'}
          </span>
          <div className="kp-wb-term-path">
            <span>${target.worker}</span>
            <span aria-hidden="true">→</span>
            <span>${guestId ?? target.keeper}</span>
            <code title=${target.generation}>${target.generation.slice(0, 12)}</code>
          </div>
        </div>
        <div className="kp-wb-term-bar-actions">
          <button
            type="button"
            ref=${finishRef}
            className="btn-ghost"
            data-testid="workbench-pty-leave-btn"
            onClick=${onLeave}
          >
            ${status.kind === 'closed'
              ? '출력 보기로 돌아가기'
              : ready
                ? '연결 종료'
                : '연결 취소'}
          </button>
        </div>
      </div>

      <div className="kp-wb-term-shell-body">
        ${status.kind === 'closed'
          ? html`
              <p className="kp-wb-term-note" role="status" data-testid="workbench-pty-closed-reason">
                ${status.reason} 입력이 자동으로 다시 전송되지는 않습니다.
              </p>
            `
          : html`
              <div
                className="fc-pty kp-wb-pty-host"
                data-shortcut-terminal="true"
                data-testid="workbench-pty-host"
                ref=${hostRef}
                role="group"
                aria-label=${`${target.keeper} VM 셸`}
                onKeyDown=${(event: ReactKeyboardEvent) => event.stopPropagation()}
                onKeyDownCapture=${(event: ReactKeyboardEvent) => {
                  if (event.shiftKey && event.key === 'Escape') {
                    event.preventDefault()
                    event.stopPropagation()
                    finishRef.current?.focus()
                  }
                }}
              ></div>
              <div className="kp-wb-term-shell-foot">
                <div className="kp-wb-term-shell-keys" role="group" aria-label="터미널 특수 키">
                  ${SPECIAL_KEYS.map(([label, data]) => html`
                    <button
                      key=${label}
                      type="button"
                      disabled=${!ready}
                      onClick=${() => channelRef.current?.key(data)}
                    >
                      ${label}
                    </button>
                  `)}
                </div>
                <span className="kp-wb-term-shell-hint">
                  연결 중에는 VM이 유지됩니다. Shift+Esc로 종료 버튼에 이동합니다.
                </span>
              </div>
            `}
      </div>
    </div>
  `
}

export interface KeeperWorkbenchTerminalPaneProps {
  readonly keeper: KeeperRosterItem
  readonly streamMode: SlotStreamMode
  readonly onPromoteLive?: () => void
  /** Optional seam for tests verifying lazy dynamic import of `workspace-pty`. */
  readonly loadWorkspacePty?: () => Promise<WorkspacePtyModule>
  /** Optional drift-poll interval override for tests (defaults to 6,000ms). */
  readonly poolPollIntervalMs?: number
  /** Optional async probe follow-up poll interval override for tests (defaults to 1,000ms). */
  readonly poolProbePollIntervalMs?: number
}

interface ScopedPoolState {
  readonly scopeKey: string
  readonly snapshot: DockedPoolSnapshot | null
  readonly loading: boolean
  readonly error: string | null
  readonly endedAt: number | null
}

interface PinnedTerminalSession {
  readonly scopeKey: string
  readonly target: Target
  readonly guestId: string | null
}

export function KeeperWorkbenchTerminalPane(props: KeeperWorkbenchTerminalPaneProps) {
  const {
    keeper,
    streamMode,
    onPromoteLive,
    loadWorkspacePty = defaultLoadWorkspacePty,
    poolPollIntervalMs = POOL_DRIFT_POLL_MS,
    poolProbePollIntervalMs = POOL_PROBE_POLL_MS,
  } = props
  const keeperName = keeper.name
  const ownership = keeper.ownership
  const session = authSession.value
  const epoch = sessionEpoch.value
  const accountId = sessionAccountId(session) ?? ''
  const workspaceId = session.kind === 'signed_in' ? session.workspaceId : ''
  const scopeKey = `${epoch}:${workspaceId}:${accountId}:${keeperName}`

  const canWatchSandbox = canAccessKeeperSandbox(ownership, session)
  const canAdminOperator = canAdminOperatorPty(ownership, session)
  const isDeclaration = Boolean(keeper.declaration)

  const [rawScreen, setScreen] = useState<TerminalPaneScreen>('watch')
  const [pinnedSession, setPinnedSession] = useState<PinnedTerminalSession | null>(null)
  const [poolState, setPoolState] = useState<ScopedPoolState>(() => ({
    scopeKey,
    snapshot: null,
    loading: false,
    error: null,
    endedAt: null,
  }))
  const [scopedNotice, setScopedNotice] = useState<{ readonly scopeKey: string; readonly text: string } | null>(null)

  // Synchronously derive scope-isolated state on render so switching Keeper or
  // sessionEpoch NEVER flashes another Keeper/session's VM target or remounts a stale PTY.
  const currentPool = poolState.scopeKey === scopeKey
    ? poolState
    : { scopeKey, snapshot: null, loading: false, error: null, endedAt: null }
  const poolSnapshot = currentPool.snapshot
  const poolLoading = currentPool.loading
  const poolError = currentPool.error
  const endedAt = currentPool.endedAt

  const activeSession = pinnedSession !== null && pinnedSession.scopeKey === scopeKey ? pinnedSession : null
  const activeTarget = activeSession?.target ?? null
  const activeGuestId = activeSession?.guestId ?? null
  const screen: TerminalPaneScreen =
    canAdminOperator && activeSession !== null ? rawScreen : 'watch'
  const teardownNotice = scopedNotice !== null && scopedNotice.scopeKey === scopeKey ? scopedNotice.text : null

  const startBtnRef = useRef<HTMLButtonElement>(null)
  const cancelBtnRef = useRef<HTMLButtonElement>(null)
  const previousScreenRef = useRef<TerminalPaneScreen>('watch')
  const poolAbortRef = useRef<AbortController | null>(null)
  const poolSeqRef = useRef(0)
  const initialPoolCheckedScopeRef = useRef<string | null>(null)
  const mountedRef = useRef(true)
  const scopeKeyRef = useRef(scopeKey)
  scopeKeyRef.current = scopeKey
  const screenRef = useRef<TerminalPaneScreen>(screen)
  screenRef.current = screen
  const activeTargetRef = useRef<Target | null>(activeTarget)
  activeTargetRef.current = activeTarget

  // Reset all transient state & immediately drop any active PTY when Keeper or sessionEpoch changes.
  useLayoutEffect(() => {
    poolAbortRef.current?.abort()
    poolAbortRef.current = null
    poolSeqRef.current += 1
    initialPoolCheckedScopeRef.current = null
    setScreen('watch')
    setPinnedSession(null)
    setPoolState({ scopeKey, snapshot: null, loading: false, error: null, endedAt: null })
    setScopedNotice(null)
  }, [scopeKey])

  // Immediately tear down review/shell if admin/operator permission is revoked mid-session.
  useLayoutEffect(() => {
    if (!canAdminOperator && (rawScreen !== 'watch' || pinnedSession !== null)) {
      poolAbortRef.current?.abort()
      poolAbortRef.current = null
      initialPoolCheckedScopeRef.current = null
      setScreen('watch')
      setPinnedSession(null)
      setPoolState({ scopeKey, snapshot: null, loading: false, error: null, endedAt: null })
      setScopedNotice({ scopeKey, text: '관리자 권한이 변경되어 터미널 연결을 종료했습니다.' })
    }
  }, [canAdminOperator, rawScreen, pinnedSession, scopeKey])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      poolAbortRef.current?.abort()
      poolAbortRef.current = null
    }
  }, [])

  const fetchPoolSnapshot = useCallback(
    async (opts: { readonly refresh?: boolean } = {}) => {
      if (!canAdminOperatorPty(ownership, authSession.peek()) || isDeclaration) return
      poolAbortRef.current?.abort()
      const controller = new AbortController()
      poolAbortRef.current = controller
      const seq = ++poolSeqRef.current
      const startEpoch = currentSessionEpoch()
      const targetScopeKey = scopeKey
      setPoolState((prev) => ({
        scopeKey: targetScopeKey,
        snapshot: prev.scopeKey === targetScopeKey ? prev.snapshot : null,
        loading: true,
        error: prev.scopeKey === targetScopeKey ? prev.error : null,
        endedAt: prev.scopeKey === targetScopeKey ? prev.endedAt : null,
      }))
      const url = opts.refresh ? `${WORKSPACE_POOL_PATH}?refresh=1` : WORKSPACE_POOL_PATH
      const res = await apiGetV2<DockedPoolSnapshot>(url, {
        signal: controller.signal,
        decode: decodeDockedWorkspacePool,
      })
      if (
        !mountedRef.current
        || controller.signal.aborted
        || seq !== poolSeqRef.current
        || !isEpochCurrent(startEpoch)
        || scopeKeyRef.current !== targetScopeKey
      ) {
        return
      }
      if (!res.ok) {
        if (accessLost(res.error)) {
          setPoolState({
            scopeKey: targetScopeKey,
            snapshot: null,
            loading: false,
            error: '관리자 권한을 확인할 수 없습니다.',
            endedAt: null,
          })
          if (screenRef.current !== 'watch') {
            setScreen('watch')
            setPinnedSession(null)
            setScopedNotice({
              scopeKey: targetScopeKey,
              text: '관리자 권한이 변경되어 터미널 연결을 종료했습니다.',
            })
          }
          return
        }
        setPoolState((prev) => ({
          scopeKey: targetScopeKey,
          snapshot: prev.scopeKey === targetScopeKey ? prev.snapshot : null,
          loading: false,
          error: '워커 상태를 읽지 못했습니다. 연결과 관리자 권한을 확인하세요.',
          endedAt: prev.scopeKey === targetScopeKey ? prev.endedAt : null,
        }))
        return
      }

      const next = res.value
      setPoolState((prev) => {
        const prevEndedAt = prev.scopeKey === targetScopeKey ? prev.endedAt : null
        const nextEndedAt =
          prevEndedAt !== null && !next.refreshing && next.observedAt !== prevEndedAt
            ? null
            : prevEndedAt
        return {
          scopeKey: targetScopeKey,
          snapshot: next,
          loading: false,
          error: null,
          endedAt: nextEndedAt,
        }
      })

      const pinnedTarget = activeTargetRef.current
      if (pinnedTarget !== null && screenRef.current !== 'watch' && hasTerminalTargetDrifted(pinnedTarget, next)) {
        const wasShell = screenRef.current === 'shell'
        setScreen('watch')
        setPinnedSession(null)
        setScopedNotice({
          scopeKey: targetScopeKey,
          text: wasShell
            ? '대상 VM 상태나 설정이 변경되어 터미널 연결을 종료했습니다.'
            : '대상 VM 상태나 설정이 변경되어 입력 확인을 취소했습니다.',
        })
      }
    },
    [ownership, isDeclaration, scopeKey],
  )

  // Fetch initial workspace-pool state ONCE per (epoch, keeperName) for Admin + Operator
  // Keeper when this slot holds a live grant (zero background reads on paused/shared_snapshot
  // slots and zero retry loops on error).
  useEffect(() => {
    if (!canAdminOperator || isDeclaration) return undefined
    if (streamMode !== 'live' && screen === 'watch') return undefined
    if (initialPoolCheckedScopeRef.current === scopeKey) return undefined
    initialPoolCheckedScopeRef.current = scopeKey
    void fetchPoolSnapshot()
    return undefined
  }, [canAdminOperator, isDeclaration, streamMode, screen, scopeKey, fetchPoolSnapshot])

  // Follow up on server-side async workspace-pool probes (`refreshing: true` or
  // `operationRunning: true`) in `watch` mode (cold cache open or post-shell
  // `?refresh=1`) until the probe settles, paused while `document.hidden` and
  // stopped immediately on settle, error, unmount, or scope change.
  useEffect(() => {
    if (!canAdminOperator || isDeclaration || screen !== 'watch') return undefined
    if (poolLoading || poolError !== null || poolSnapshot === null) return undefined
    if (!poolSnapshot.refreshing && !poolSnapshot.operationRunning) return undefined
    if (streamMode !== 'live' && endedAt === null) return undefined

    let timer: ReturnType<typeof setTimeout> | null = null
    let disposed = false

    const schedule = () => {
      if (disposed || document.hidden) return
      timer = setTimeout(() => {
        timer = null
        if (!disposed && !document.hidden) {
          void fetchPoolSnapshot()
        }
      }, poolProbePollIntervalMs)
    }

    const onVisibility = () => {
      if (timer !== null) {
        clearTimeout(timer)
        timer = null
      }
      if (!document.hidden && !disposed) {
        void fetchPoolSnapshot()
      }
    }

    document.addEventListener('visibilitychange', onVisibility)
    schedule()
    return () => {
      disposed = true
      if (timer !== null) clearTimeout(timer)
      document.removeEventListener('visibilitychange', onVisibility)
    }
  }, [
    canAdminOperator,
    isDeclaration,
    screen,
    streamMode,
    poolSnapshot,
    poolLoading,
    poolError,
    endedAt,
    poolProbePollIntervalMs,
    fetchPoolSnapshot,
  ])

  // While in `review` or `shell`, poll workspace-pool periodically (paused while
  // document.hidden) so worker/generation/revision drift tears down PTY promptly.
  useEffect(() => {
    if (!canAdminOperator || isDeclaration || screen === 'watch') return undefined
    let timer: ReturnType<typeof setTimeout> | null = null
    let disposed = false

    const schedule = () => {
      if (disposed || document.hidden) return
      timer = setTimeout(() => {
        timer = null
        if (disposed || document.hidden) return
        void fetchPoolSnapshot().finally(() => {
          if (!disposed) schedule()
        })
      }, poolPollIntervalMs)
    }

    const onVisibility = () => {
      if (timer !== null) {
        clearTimeout(timer)
        timer = null
      }
      if (!document.hidden && !disposed) {
        void fetchPoolSnapshot().finally(() => {
          if (!disposed) schedule()
        })
      }
    }

    document.addEventListener('visibilitychange', onVisibility)
    schedule()
    return () => {
      disposed = true
      if (timer !== null) clearTimeout(timer)
      document.removeEventListener('visibilitychange', onVisibility)
    }
  }, [canAdminOperator, isDeclaration, screen, poolPollIntervalMs, fetchPoolSnapshot])

  // Focus management matching `workspace-terminal.ts` across watch <-> review transitions.
  useEffect(() => {
    if (screen === 'review') {
      cancelBtnRef.current?.focus()
    } else if (screen === 'watch' && previousScreenRef.current !== 'watch') {
      const btn = startBtnRef.current
      if (btn && !btn.disabled) btn.focus()
    }
    previousScreenRef.current = screen
  }, [screen])

  const availability = useMemo<DockedPtyAvailability | null>(() => {
    if (!canAdminOperator || poolSnapshot === null) return null
    return evaluateDockedPtyAvailability(keeperName, poolSnapshot, endedAt)
  }, [canAdminOperator, keeperName, poolSnapshot, endedAt])

  const handleEnterReview = () => {
    if (!canAdminOperator || availability?.kind !== 'ready') return
    setScopedNotice(null)
    setPinnedSession({
      scopeKey,
      target: availability.target,
      guestId: availability.guestId,
    })
    setScreen('review')
  }

  const handleConfirmShell = () => {
    if (!canAdminOperator || screen !== 'review' || activeTarget === null) return
    if (availability?.kind !== 'ready') return
    if (poolSnapshot !== null && hasTerminalTargetDrifted(activeTarget, poolSnapshot)) {
      setScreen('watch')
      setPinnedSession(null)
      setScopedNotice({
        scopeKey,
        text: '대상 VM 상태나 설정이 변경되어 입력 확인을 취소했습니다.',
      })
      return
    }
    setScopedNotice(null)
    setScreen('shell')
  }

  const handleLeaveToWatch = useCallback(() => {
    const wasShell = screenRef.current === 'shell'
    setScreen('watch')
    setPinnedSession(null)
    if (wasShell) {
      const closedObservedAt = poolSnapshot?.observedAt ?? null
      setPoolState((prev) => ({
        scopeKey,
        snapshot: prev.scopeKey === scopeKey ? prev.snapshot : null,
        loading: prev.scopeKey === scopeKey ? prev.loading : false,
        error: prev.scopeKey === scopeKey ? prev.error : null,
        endedAt: closedObservedAt,
      }))
      void fetchPoolSnapshot({ refresh: true })
    }
  }, [poolSnapshot?.observedAt, scopeKey, fetchPoolSnapshot])

  const handleTeardown = useCallback((reason: string) => {
    setScreen('watch')
    setPinnedSession(null)
    setScopedNotice({ scopeKey, text: reason })
  }, [scopeKey])

  if (!canWatchSandbox) {
    const personOwned = isPersonKeeper(ownership)
    const unknownOwnership = !ownership || ownership.kind === 'unknown'
    return html`
      <div className="kp-wb-term kp-wb-term-locked" data-testid="workbench-terminal-locked">
        <div className="kp-wall-tile-locked" role="status">
          ${personOwned
            ? '개인 Keeper의 샌드박스 출력은 소유자 또는 관리자만 볼 수 있습니다.'
            : unknownOwnership
              ? 'Keeper 소유권을 확인할 수 없어 샌드박스 터미널 접근이 차단되었습니다.'
              : '작업 공간 구성원(Admin/Worker)만 샌드박스 출력을 조회할 수 있습니다.'}
        </div>
      </div>
    `
  }

  if (isDeclaration) {
    return html`
      <div className="kp-wb-term kp-wb-term-locked" data-testid="workbench-terminal-declaration">
        <div className="kp-wall-tile-locked" role="status">
          아직 시작되지 않은 선언 전용 Keeper입니다. 실행 후 샌드박스 출력과 VM 터미널을 확인할 수 있습니다.
        </div>
      </div>
    `
  }

  const pausedNotice = pausedStreamCopy(streamMode)
  const sseActive = screen === 'watch' && streamMode === 'live'

  const reviewBlocked =
    screen === 'review'
      ? (poolError
          ?? (availability?.kind === 'blocked' ? availability.reason : null)
          ?? (activeTarget !== null && poolSnapshot !== null && hasTerminalTargetDrifted(activeTarget, poolSnapshot)
            ? '대상 VM 상태나 설정이 변경되었습니다.'
            : null))
      : null

  const watchBlockedReason = !canAdminOperator
    ? null
    : poolError
      ?? (availability?.kind === 'blocked' ? availability.reason : null)
      ?? (poolSnapshot === null && !poolLoading && streamMode !== 'live'
        ? '슬롯을 실시간으로 전환하거나 VM 상태를 확인하면 직접 입력 가능 여부를 조회합니다.'
        : null)

  const displayTarget = activeTarget ?? (availability?.target ?? null)
  const displayGuestId = activeGuestId ?? (availability?.guestId ?? null)

  return html`
    <section
      className="kp-wb-term"
      data-testid="workbench-terminal-pane"
      data-screen=${screen}
      data-stream-mode=${streamMode}
      data-sse-active=${sseActive ? 'true' : 'false'}
      aria-label=${`${keeperName} 샌드박스 터미널`}
      onKeyDown=${(event: ReactKeyboardEvent<HTMLElement>) => {
        if (screen !== 'review' || !isDismissEscape(event)) return
        event.preventDefault()
        event.stopPropagation()
        handleLeaveToWatch()
      }}
    >
      ${screen === 'shell' && activeTarget !== null && canAdminOperator
        ? html`
            <${DockedPtyShell}
              key=${`${scopeKey}:${activeTarget.worker}:${activeTarget.generation}:${activeTarget.revision}`}
              target=${activeTarget}
              guestId=${displayGuestId}
              ownership=${ownership}
              loadWorkspacePty=${loadWorkspacePty}
              onLeave=${handleLeaveToWatch}
              onTeardown=${handleTeardown}
            />
          `
        : screen === 'review' && activeTarget !== null && canAdminOperator
          ? html`
              <div className="kp-wb-term-bar">
                <div className="kp-wb-term-bar-left">
                  <span className="kp-wb-term-mode" data-tone="warn">직접 입력 확인</span>
                  <div className="kp-wb-term-path">
                    <span>${activeTarget.worker}</span>
                    <span aria-hidden="true">→</span>
                    <span>${displayGuestId ?? keeperName}</span>
                    <code title=${activeTarget.generation}>${activeTarget.generation.slice(0, 12)}</code>
                  </div>
                </div>
              </div>
              <section
                className="kp-wb-term-review"
                aria-label="직접 입력 확인"
                data-testid="workbench-pty-review"
              >
                <div className="kp-wb-term-review-card">
                  <h3>${keeperName}의 실행 중인 VM에서 셸을 열까요?</h3>
                  <p>
                    별도 셸에서 같은 작업 디스크를 사용합니다. 파일 변경은 Keeper에게도 반영됩니다.
                    실행 중인 작업에 영향을 줄 수 있습니다.
                  </p>
                  <p>
                    연결 중에는 VM이 꺼지지 않습니다. 한 번에 한 명만 연결할 수 있고 최대 1시간 동안 유지됩니다.
                    명령과 출력은 운영 감사 로그에 저장하지 않습니다.
                  </p>
                  ${reviewBlocked && html`
                    <p role="alert" data-testid="workbench-pty-review-blocked">${reviewBlocked}</p>
                  `}
                  <div className="kp-wb-term-review-buttons">
                    <button
                      type="button"
                      ref=${cancelBtnRef}
                      className="btn-ghost"
                      data-testid="workbench-pty-cancel-btn"
                      onClick=${handleLeaveToWatch}
                    >
                      취소
                    </button>
                    <button
                      type="button"
                      className="btn-primary"
                      data-testid="workbench-pty-confirm-btn"
                      disabled=${reviewBlocked !== null}
                      onClick=${handleConfirmShell}
                    >
                      이 VM에서 입력 허용
                    </button>
                  </div>
                </div>
              </section>
            `
          : html`
              <div className="kp-wb-term-bar">
                <div className="kp-wb-term-bar-left">
                  <span className="kp-wb-term-mode" data-testid="workbench-terminal-mode-label">
                    읽기 전용
                  </span>
                  ${displayTarget && html`
                    <div className="kp-wb-term-path" data-testid="workbench-terminal-target-path">
                      <span>${displayTarget.worker}</span>
                      <span aria-hidden="true">→</span>
                      <span>${displayGuestId ?? keeperName}</span>
                      <code title=${displayTarget.generation}>${displayTarget.generation.slice(0, 12)}</code>
                    </div>
                  `}
                  ${!canAdminOperator && html`
                    <span className="kp-pill" data-testid="workbench-terminal-readonly-badge">
                      직접 입력은 운영자(Admin) 전용
                    </span>
                  `}
                </div>

                ${canAdminOperator && html`
                  <div className="kp-wb-term-bar-actions">
                    <button
                      type="button"
                      className="btn-ghost"
                      data-testid="workbench-terminal-check-vm-btn"
                      disabled=${poolLoading}
                      aria-busy=${poolLoading}
                      onClick=${() => void fetchPoolSnapshot({ refresh: true })}
                    >
                      <${RefreshCw} size=${12} aria-hidden="true" />
                      <span>${poolLoading ? '확인 중…' : 'VM 상태 확인'}</span>
                    </button>
                    <button
                      type="button"
                      ref=${startBtnRef}
                      className="btn-primary"
                      data-testid="workbench-pty-open-btn"
                      disabled=${availability?.kind !== 'ready' || poolError !== null}
                      title=${watchBlockedReason ?? '확인 절차를 거쳐 실행 중인 VM 셸 열기'}
                      onClick=${handleEnterReview}
                    >
                      <${Terminal} size=${12} aria-hidden="true" />
                      <span>직접 입력</span>
                    </button>
                  </div>
                `}
              </div>

              ${teardownNotice && html`
                <div
                  className="kp-wb-term-banner"
                  data-tone="warn"
                  role="status"
                  data-testid="workbench-terminal-teardown-notice"
                >
                  <span>${teardownNotice}</span>
                </div>
              `}

              ${pausedNotice && html`
                <div
                  className="kp-wb-term-banner"
                  data-tone=${streamMode === 'disconnected' ? 'bad' : 'info'}
                  role="status"
                  data-testid="workbench-terminal-stream-paused"
                >
                  <span>${pausedNotice}</span>
                  ${streamMode === 'shared_snapshot' && onPromoteLive && html`
                    <button
                      type="button"
                      className="btn-ghost"
                      data-testid="workbench-terminal-promote-btn"
                      onClick=${onPromoteLive}
                    >
                      실시간 연결로 전환
                    </button>
                  `}
                </div>
              `}

              <div className="kp-wb-term-watch">
                <p className="kp-wb-term-note">
                  Keeper가 실행한 명령의 읽기 전용 출력입니다.
                  ${watchBlockedReason && html` <strong>${watchBlockedReason}</strong>`}
                </p>
                <${KeeperSandboxTerminal}
                  key=${`${epoch}:${keeperName}`}
                  keeperName=${keeperName}
                  ownership=${ownership}
                  sandboxBackend=${keeper.sandbox_profile}
                  inVmDialog=${true}
                  active=${sseActive}
                  pausedReason=${pausedNotice}
                />
              </div>
            `}
    </section>
  `
}
