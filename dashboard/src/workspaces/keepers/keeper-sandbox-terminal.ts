/**
 * Live Sandbox Terminal Output Viewer for Keeper `Work & Sandbox` tab.
 *
 * - Authenticated `fetch` SSE streaming against `GET /api/v1/dashboard/execute-output/:keeper`
 *   (session cookie via `credentials: same-origin` + `sessionEpoch` + `AbortController` — never raw EventSource)
 * - Handles `snapshot`, `no_task`, `task_opened`, `line`, `task_closed`, `gap` events
 * - Pure ANSI SGR rendering via `parseAnsiSgr` as text nodes (never `dangerouslySetInnerHTML`)
 * - Capped DOM line buffer (2,000 lines) with head-drop notice
 * - Default-collapsed Host Container / VM Logs disclosure (`Query.keeperSandboxLogs`)
 */

import { html } from '../../lib/html'
import { tCommon } from '../../lib/copy'
import { copyToClipboard } from '../../components/common/copyable-code'
import { useCallback, useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import {
  authSession,
  currentSessionEpoch,
  isEpochCurrent,
  resolveWorkspaceUrl,
  sessionEpoch,
} from '../../core/auth'
import { canAccessKeeperSandbox, keeperOwnershipKey } from './keeper-access'
import type { KeeperOwnership } from './types'
import { transientReadStatus } from '../../lib/http-read'
import { readKeeperSandboxLogs, type SandboxLogsPayload } from './keeper-sandbox-logs-read'
import { isSseResponse, readSse } from '../../lib/sse-reader'
import { parseAnsiSgr, stripAnsi, type AnsiSpan } from '../../lib/ansi-sgr'
import { pushShellToast } from '../../shell/shell-state'
import '../infra/infra.css'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'

export const MAX_TERMINAL_LINES = 2_000

export type TerminalLineStream = 'cmd' | 'stdout' | 'stderr' | 'status' | 'system'

export interface TerminalLine {
  readonly id: string
  readonly seq: number | null
  readonly stream: TerminalLineStream
  readonly text: string
  readonly exitCode?: number | null
  readonly exitOk?: boolean | null
  readonly tsMs?: number | null
}

export interface ActiveTerminalCommand {
  readonly streamId: number | null
  readonly taskId: string | null
  readonly command: string
  readonly cwd: string | null
  readonly sandboxProfile: string | null
}

export interface TerminalGapNotice {
  readonly missingFromSeq: number | null
  readonly missingToSeq: number | null
  readonly missingCount: number | null
  readonly firstRetainedSeq: number | null
  readonly bytesDroppedStdout: number
  readonly bytesDroppedStderr: number
}

export interface TerminalStreamState {
  readonly lines: readonly TerminalLine[]
  readonly headDroppedCount: number
  readonly activeCommand: ActiveTerminalCommand | null
  readonly noTask: boolean
  readonly gap: TerminalGapNotice
  readonly lastSeq: number | null
  readonly sandboxProfile: string | null
}

export type TerminalConnectionStatus = 'connecting' | 'connected' | 'paused' | 'disconnected'
export type TerminalStreamFilter = 'all' | 'stdout' | 'stderr'
export type TerminalHeightPreset = 'compact' | 'standard' | 'tall'

const HEIGHT_PRESET_PX: Readonly<Record<TerminalHeightPreset, number>> = {
  compact: 180,
  standard: 320,
  tall: 520,
}

export function formatExitStatus(status: unknown): {
  readonly label: string
  readonly code: number | null
  readonly ok: boolean | null
} {
  if (typeof status === 'number' && Number.isFinite(status)) {
    return { label: `exit ${status}`, code: status, ok: status === 0 }
  }
  if (typeof status === 'string' && status.trim()) {
    const t = status.trim()
    const m = /^exited[:\s]+(\d+)$/i.exec(t)
    if (m) {
      const code = Number(m[1])
      return { label: `exit ${code}`, code, ok: code === 0 }
    }
    return { label: t, code: null, ok: t === 'ok' || t === '0' ? true : null }
  }
  if (isRecord(status)) {
    const exited = asFiniteNumber(status.exited) ?? asFiniteNumber(status.code) ?? asFiniteNumber(status.exit_code)
    if (exited !== null) {
      return { label: `exit ${exited}`, code: exited, ok: exited === 0 }
    }
    const signaled = asFiniteNumber(status.signaled) ?? asFiniteNumber(status.signal)
    if (signaled !== null) {
      return { label: `signal ${signaled}`, code: signaled, ok: false }
    }
    const kind = asNonEmptyString(status.kind) ?? asNonEmptyString(status.status)
    if (kind) return { label: kind, code: null, ok: kind === 'ok' ? true : false }
  }
  return { label: 'closed', code: null, ok: null }
}

export function createInitialTerminalState(): TerminalStreamState {
  return {
    lines: [],
    headDroppedCount: 0,
    activeCommand: null,
    noTask: false,
    gap: {
      missingFromSeq: null,
      missingToSeq: null,
      missingCount: null,
      firstRetainedSeq: null,
      bytesDroppedStdout: 0,
      bytesDroppedStderr: 0,
    },
    lastSeq: null,
    sandboxProfile: null,
  }
}

let syntheticLineSeq = 0
function nextSyntheticId(prefix: string): string {
  syntheticLineSeq += 1
  return `${prefix}-${syntheticLineSeq}`
}

function normalizeStreamKind(raw: unknown): TerminalLineStream {
  if (raw === 'cmd' || raw === 'stdout' || raw === 'stderr' || raw === 'status' || raw === 'system') {
    return raw
  }
  return 'stdout'
}

function decodeLineObject(raw: unknown): TerminalLine | null {
  if (!isRecord(raw)) return null
  if (typeof raw.text !== 'string') return null
  const seq = asFiniteNumber(raw.seq)
  const stream = normalizeStreamKind(raw.stream)
  return {
    id: seq !== null ? `seq-${seq}` : nextSyntheticId(stream),
    seq,
    stream,
    text: raw.text,
    tsMs: asFiniteNumber(raw.ts_ms),
  }
}

function appendCapped(
  existing: readonly TerminalLine[],
  incoming: readonly TerminalLine[],
  prevHeadDropped: number,
  cap = MAX_TERMINAL_LINES,
): { readonly lines: readonly TerminalLine[]; readonly headDroppedCount: number } {
  if (incoming.length === 0) return { lines: existing, headDroppedCount: prevHeadDropped }
  const combined = [...existing, ...incoming]
  if (combined.length <= cap) {
    return { lines: combined, headDroppedCount: prevHeadDropped }
  }
  const dropped = combined.length - cap
  return {
    lines: combined.slice(dropped),
    headDroppedCount: prevHeadDropped + dropped,
  }
}

function pickActiveCommand(rec: Record<string, unknown>): ActiveTerminalCommand | null {
  const streams = Array.isArray(rec.active_streams) ? rec.active_streams : []
  for (let i = streams.length - 1; i >= 0; i -= 1) {
    const item = streams[i]
    if (!isRecord(item)) continue
    const cmd = asNonEmptyString(item.command)
    if (!cmd) continue
    return {
      streamId: asFiniteNumber(item.stream_id),
      taskId: asNonEmptyString(item.task_id),
      command: cmd,
      cwd: asNonEmptyString(item.cwd) ?? asNonEmptyString(rec.cwd),
      sandboxProfile: asNonEmptyString(item.sandbox_profile) ?? asNonEmptyString(rec.sandbox_profile),
    }
  }
  const directCmd = asNonEmptyString(rec.command)
  if (directCmd) {
    return {
      streamId: asFiniteNumber(rec.stream_id),
      taskId: asNonEmptyString(rec.task_id),
      command: directCmd,
      cwd: asNonEmptyString(rec.cwd),
      sandboxProfile: asNonEmptyString(rec.sandbox_profile),
    }
  }
  return null
}

export function reduceTerminalEvent(
  state: TerminalStreamState,
  rawEvent: unknown,
  cap = MAX_TERMINAL_LINES,
): TerminalStreamState {
  if (!isRecord(rawEvent)) return state
  const type = asNonEmptyString(rawEvent.type) ?? asNonEmptyString(rawEvent.kind)
  if (!type) return state

  const eventSandboxProfile = asNonEmptyString(rawEvent.sandbox_profile) ?? state.sandboxProfile
  const droppedOut = asFiniteNumber(rawEvent.bytes_dropped_stdout)
  const droppedErr = asFiniteNumber(rawEvent.bytes_dropped_stderr)

  const mergeDrops = (g: TerminalGapNotice): TerminalGapNotice => ({
    ...g,
    bytesDroppedStdout: droppedOut !== null ? Math.max(g.bytesDroppedStdout, droppedOut) : g.bytesDroppedStdout,
    bytesDroppedStderr: droppedErr !== null ? Math.max(g.bytesDroppedStderr, droppedErr) : g.bytesDroppedStderr,
  })

  switch (type) {
    case 'snapshot': {
      const rawLines = Array.isArray(rawEvent.lines) ? rawEvent.lines : []
      const decodedLines: TerminalLine[] = []
      for (const item of rawLines) {
        const line = decodeLineObject(item)
        if (line) decodedLines.push(line)
      }
      // The server sends only its newest rows and counts the older rows it
      // still holds but left out in `lines_omitted`.
      const capped = appendCapped([], decodedLines, asFiniteNumber(rawEvent.lines_omitted) ?? 0, cap)
      const activeCommand = pickActiveCommand(rawEvent)
      const firstRetained = asFiniteNumber(rawEvent.first_retained_seq)
      const lastSeq = asFiniteNumber(rawEvent.last_seq) ?? decodedLines.at(-1)?.seq ?? state.lastSeq
      return {
        lines: capped.lines,
        headDroppedCount: capped.headDroppedCount,
        activeCommand,
        noTask: decodedLines.length === 0 && activeCommand === null,
        gap: mergeDrops({
          ...state.gap,
          firstRetainedSeq: firstRetained ?? state.gap.firstRetainedSeq,
        }),
        lastSeq,
        sandboxProfile: activeCommand?.sandboxProfile ?? eventSandboxProfile,
      }
    }

    case 'no_task': {
      return {
        ...state,
        activeCommand: null,
        noTask: state.lines.length === 0,
        sandboxProfile: eventSandboxProfile,
      }
    }

    case 'task_opened': {
      const cmd = pickActiveCommand(rawEvent)
      const seq = asFiniteNumber(rawEvent.seq)
      const incoming: TerminalLine[] = []
      if (cmd?.command) {
        incoming.push({
          id: seq !== null ? `open-${seq}` : nextSyntheticId('cmd'),
          seq,
          stream: 'cmd',
          text: cmd.command,
        })
      }
      const capped = appendCapped(state.lines, incoming, state.headDroppedCount, cap)
      return {
        ...state,
        lines: capped.lines,
        headDroppedCount: capped.headDroppedCount,
        activeCommand: cmd ?? state.activeCommand,
        noTask: false,
        lastSeq: seq ?? state.lastSeq,
        sandboxProfile: cmd?.sandboxProfile ?? eventSandboxProfile,
      }
    }

    case 'line': {
      const candidate = isRecord(rawEvent.line) ? rawEvent.line : rawEvent
      const line = decodeLineObject(candidate)
      if (!line) return state
      if (line.seq !== null && state.lastSeq !== null && line.seq <= state.lastSeq) {
        return state
      }
      const capped = appendCapped(state.lines, [line], state.headDroppedCount, cap)
      return {
        ...state,
        lines: capped.lines,
        headDroppedCount: capped.headDroppedCount,
        noTask: false,
        gap: mergeDrops(state.gap),
        lastSeq: line.seq ?? state.lastSeq,
        sandboxProfile: eventSandboxProfile,
      }
    }

    case 'task_closed': {
      const seq = asFiniteNumber(rawEvent.seq)
      const exitInfo = formatExitStatus(rawEvent.status)
      const statusLine: TerminalLine = {
        id: seq !== null ? `close-${seq}` : nextSyntheticId('status'),
        seq,
        stream: 'status',
        text: exitInfo.label,
        exitCode: exitInfo.code,
        exitOk: exitInfo.ok,
      }
      const capped = appendCapped(state.lines, [statusLine], state.headDroppedCount, cap)
      const closedStreamId = asFiniteNumber(rawEvent.stream_id)
      const stillActive =
        state.activeCommand !== null
        && closedStreamId !== null
        && state.activeCommand.streamId !== null
        && state.activeCommand.streamId !== closedStreamId
          ? state.activeCommand
          : null
      return {
        ...state,
        lines: capped.lines,
        headDroppedCount: capped.headDroppedCount,
        activeCommand: stillActive,
        noTask: false,
        gap: mergeDrops(state.gap),
        lastSeq: seq ?? state.lastSeq,
        sandboxProfile: eventSandboxProfile,
      }
    }

    case 'gap': {
      return {
        ...state,
        gap: mergeDrops({
          ...state.gap,
          missingFromSeq: asFiniteNumber(rawEvent.missing_from_seq) ?? state.gap.missingFromSeq,
          missingToSeq: asFiniteNumber(rawEvent.missing_to_seq) ?? state.gap.missingToSeq,
          missingCount: asFiniteNumber(rawEvent.missing_count) ?? state.gap.missingCount,
        }),
      }
    }

    default:
      return state
  }
}

function hasGapWarning(gap: TerminalGapNotice): boolean {
  return (
    (gap.missingCount !== null && gap.missingCount > 0)
    || (gap.firstRetainedSeq !== null && gap.firstRetainedSeq > 1)
    || gap.bytesDroppedStdout > 0
    || gap.bytesDroppedStderr > 0
  )
}

function renderAnsiSpans(text: string, ansiEnabled: boolean) {
  if (!ansiEnabled) return stripAnsi(text)
  const spans: AnsiSpan[] = parseAnsiSgr(text)
  if (spans.length === 0) return ''
  return spans.map((span, idx) => {
    const s = span.style
    const hasStyle = Boolean(s.fg || s.bg || s.bold || s.dim || s.italic || s.underline)
    if (!hasStyle) return span.text
    const inlineStyle: Record<string, string | number> = {}
    if (s.fg) inlineStyle.color = s.fg
    if (s.bg) inlineStyle.backgroundColor = s.bg
    if (s.bold) inlineStyle.fontWeight = 700
    if (s.dim) inlineStyle.opacity = 0.65
    if (s.italic) inlineStyle.fontStyle = 'italic'
    if (s.underline) inlineStyle.textDecoration = 'underline'
    return html`<span key=${idx} style=${inlineStyle}>${span.text}</span>`
  })
}

export interface KeeperSandboxTerminalProps {
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
  readonly sandboxBackend?: string | null
  /** A VM dialog already identifies the guest and sizes its output. */
  readonly inVmDialog?: boolean
  /**
   * When `false`, pauses/aborts the SSE stream cleanly while retaining
   * already-received output lines for read-only inspection. Defaults to `true`
   * so existing callers remain unchanged.
   */
  readonly active?: boolean
  /** Optional status text shown in the empty state while `active === false`. */
  readonly pausedReason?: string | null
}

export function KeeperSandboxTerminal(props: KeeperSandboxTerminalProps) {
  const { keeperName, ownership, sandboxBackend = null, active = true, pausedReason = null } = props
  const ownershipKey = keeperOwnershipKey(ownership)
  const epoch = sessionEpoch.value
  const canStreamSandbox = canAccessKeeperSandbox(ownership, authSession.value)

  const [connStatus, setConnStatus] = useState<TerminalConnectionStatus>(() => (
    active && canStreamSandbox ? 'connecting' : active ? 'disconnected' : 'paused'
  ))
  const [connDetail, setConnDetail] = useState<string | null>(null)
  const [termState, setTermState] = useState<TerminalStreamState>(() => createInitialTerminalState())
  const [reconnectToken, setReconnectToken] = useState(0)

  const [ansiEnabled, setAnsiEnabled] = useState(true)
  const [streamFilter, setStreamFilter] = useState<TerminalStreamFilter>('all')
  const [textFilter, setTextFilter] = useState('')
  const [autoScroll, setAutoScroll] = useState(true)
  const [heightPreset, setHeightPreset] = useState<TerminalHeightPreset>('standard')

  // Host container / VM logs disclosure state
  const [hostLogsOpen, setHostLogsOpen] = useState(false)
  const [hostLogsLoading, setHostLogsLoading] = useState(false)
  const [hostLogsError, setHostLogsError] = useState<string | null>(null)
  const [hostLogsData, setHostLogsData] = useState<SandboxLogsPayload | null>(null)
  const hostLogsAbortRef = useRef<AbortController | null>(null)
  const prevStreamTargetRef = useRef(`${epoch}:${keeperName}`)

  const viewportRef = useRef<HTMLDivElement>(null)
  const reconnectTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  // Reset buffered output and host logs when switching Keeper or session epoch
  // so lines from another Keeper/session never bleed across.
  useEffect(() => {
    const nextKey = `${epoch}:${keeperName}`
    if (prevStreamTargetRef.current === nextKey) return
    prevStreamTargetRef.current = nextKey
    hostLogsAbortRef.current?.abort()
    hostLogsAbortRef.current = null
    setTermState(createInitialTerminalState())
    setHostLogsOpen(false)
    setHostLogsLoading(false)
    setHostLogsError(null)
    setHostLogsData(null)
    setConnDetail(null)
  }, [keeperName, epoch])

  // Authenticated fetch SSE stream to GET /api/v1/dashboard/execute-output/:keeper
  useEffect(() => {
    const trimmed = typeof keeperName === 'string' ? keeperName.trim() : ''
    if (!trimmed || !canStreamSandbox) {
      setConnStatus('disconnected')
      return
    }
    if (!active) {
      setConnStatus('paused')
      setConnDetail(null)
      return
    }

    const startEpoch = currentSessionEpoch()
    const controller = new AbortController()
    let disposed = false

    const clearTimer = () => {
      if (reconnectTimerRef.current !== null) {
        clearTimeout(reconnectTimerRef.current)
        reconnectTimerRef.current = null
      }
    }

    const abortStream = () => {
      disposed = true
      clearTimer()
      controller.abort()
    }

    const unsubEpoch = sessionEpoch.subscribe((nextEpoch) => {
      if (nextEpoch !== startEpoch) abortStream()
    })

    const run = async () => {
      setConnStatus('connecting')
      setConnDetail(null)

      const headers: Record<string, string> = { Accept: 'text/event-stream' }
      const url = resolveWorkspaceUrl(`/api/v1/dashboard/execute-output/${encodeURIComponent(trimmed)}`)

      try {
        const res = await fetch(url, {
          method: 'GET',
          credentials: 'same-origin',
          headers,
          signal: controller.signal,
        })
        if (disposed || controller.signal.aborted || !isEpochCurrent(startEpoch)) return

        if (!res.ok) {
          setConnStatus('disconnected')
          setConnDetail(`HTTP ${res.status}`)
          // Reconnect only on transient failures (408/429/5xx).
          if (transientReadStatus(res.status)) {
            reconnectTimerRef.current = setTimeout(() => {
              if (!disposed && isEpochCurrent(startEpoch)) {
                setReconnectToken((n) => n + 1)
              }
            }, 3_000)
          }
          return
        }

        const ct = res.headers.get('content-type') ?? ''
        if (!isSseResponse(res)) {
          setConnStatus('disconnected')
          setConnDetail(ct ? `예상치 못한 응답 형식 (${ct})` : '스트림 본문 없음')
          return
        }

        setConnStatus('connected')
        let events: Record<string, unknown>[] = []
        await readSse(res.body, (_name, data) => {
          let event: unknown
          try { event = JSON.parse(data) } catch { return }
          if (isRecord(event)) events.push(event)
        }, {
          signal: controller.signal,
          onChunkEnd: () => {
            if (!events.length || disposed || !isEpochCurrent(startEpoch)) return
            const incoming = events
            events = []
            setTermState(prev => incoming.reduce((state, event) => reduceTerminalEvent(state, event), prev))
          },
        })

        if (!disposed && !controller.signal.aborted && isEpochCurrent(startEpoch)) {
          setConnStatus('disconnected')
          setConnDetail('스트림 종료')
        }
      } catch (err) {
        if (disposed || controller.signal.aborted || !isEpochCurrent(startEpoch)) return
        setConnStatus('disconnected')
        setConnDetail(err instanceof Error ? err.message : '연결 오류')
      }
    }

    void run()

    return () => {
      unsubEpoch()
      abortStream()
    }
  }, [keeperName, epoch, reconnectToken, canStreamSandbox, active])

  // Auto-scroll to bottom when enabled and lines grow.
  useEffect(() => {
    if (!autoScroll) return
    const el = viewportRef.current
    if (!el) return
    el.scrollTop = el.scrollHeight
  }, [termState.lines, autoScroll])

  const handleViewportScroll = useCallback(() => {
    const el = viewportRef.current
    if (!el) return
    const distanceFromBottom = el.scrollHeight - el.scrollTop - el.clientHeight
    if (distanceFromBottom > 32 && autoScroll) {
      setAutoScroll(false)
    } else if (distanceFromBottom <= 8 && !autoScroll) {
      setAutoScroll(true)
    }
  }, [autoScroll])

  const jumpToBottom = useCallback(() => {
    setAutoScroll(true)
    const el = viewportRef.current
    if (el) el.scrollTop = el.scrollHeight
  }, [])

  const filteredLines = useMemo(() => {
    const query = textFilter.trim().toLowerCase()
    return termState.lines.filter((line) => {
      if (streamFilter === 'stdout' && line.stream !== 'stdout') return false
      if (streamFilter === 'stderr' && line.stream !== 'stderr') return false
      if (query) {
        const plain = stripAnsi(line.text).toLowerCase()
        if (!plain.includes(query)) return false
      }
      return true
    })
  }, [termState.lines, streamFilter, textFilter])

  const handleCopyOutput = useCallback(async () => {
    const text = filteredLines
      .map((l) => (l.stream === 'cmd' ? `$ ${stripAnsi(l.text)}` : stripAnsi(l.text)))
      .join('\n')
    const ok = await copyToClipboard(text)
    if (ok) {
      pushShellToast('터미널 출력을 클립보드에 복사했습니다.', 'success')
    } else {
      pushShellToast(tCommon('clipboardUnsupported'), 'warning')
    }
  }, [filteredLines])

  const handleClearBuffer = useCallback(() => {
    setTermState((prev) => ({
      ...prev,
      lines: [],
      headDroppedCount: 0,
    }))
  }, [])

  const loadHostLogs = useCallback(async () => {
    if (!canAccessKeeperSandbox(ownership, authSession.peek())) return
    hostLogsAbortRef.current?.abort()
    const ctrl = new AbortController()
    hostLogsAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setHostLogsLoading(true)
    setHostLogsError(null)
    const res = await readKeeperSandboxLogs(keeperName, { signal: ctrl.signal })
    if (ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    setHostLogsLoading(false)
    if (!res.ok) {
      setHostLogsError(res.error.message)
      return
    }
    setHostLogsData(res.value)
  }, [keeperName, ownershipKey])

  useEffect(() => () => {
    hostLogsAbortRef.current?.abort()
    hostLogsAbortRef.current = null
  }, [])

  const handleToggleHostLogs = useCallback((e: SyntheticEvent) => {
    if (!canStreamSandbox) return
    const details = e.currentTarget as HTMLDetailsElement
    const open = details.open
    setHostLogsOpen(open)
    if (open && !hostLogsData && !hostLogsLoading) {
      void loadHostLogs()
    }
  }, [canStreamSandbox, hostLogsData, hostLogsLoading, loadHostLogs])

  const statusMeta = useMemo(() => {
    if (connStatus === 'connecting') return { label: '연결 중', tone: 'info' as const }
    if (connStatus === 'paused') return { label: '일시정지', tone: 'idle' as const }
    if (connStatus === 'disconnected') return { label: '연결 끊김', tone: 'bad' as const }
    if (termState.activeCommand) return { label: '실행 중', tone: 'ok' as const }
    return { label: '대기', tone: 'idle' as const }
  }, [connStatus, termState.activeCommand])

  const effectiveBackend = termState.sandboxProfile ?? sandboxBackend
  const showGapBanner = hasGapWarning(termState.gap)

  return html`
    <section className="kp-card kst-root" data-testid="keeper-sandbox-terminal" aria-label="실시간 샌드박스 터미널">
      <!-- Header bar -->
      <div className="kst-head">
        <div className="kst-head-left">
          <span
            className="kst-status-pill"
            data-tone=${statusMeta.tone}
            data-testid="kst-status-pill"
            role="status"
          >
            <span className="kst-status-dot" aria-hidden="true" />
            <span>${statusMeta.label}</span>
          </span>
          <h3 className="kst-title">실시간 출력</h3>
          ${effectiveBackend && !props.inVmDialog && html`
            <span className="kst-badge mono" data-testid="kst-backend-badge">sandbox: ${effectiveBackend}</span>
          `}
          ${connDetail && connStatus === 'disconnected' && html`
            <span className="kst-conn-detail mono" role="status">${connDetail}</span>
          `}
        </div>

        <div className="kst-head-actions">
          <button
            type="button"
            className="btn-ghost kst-btn"
            data-testid="kst-reconnect-btn"
            disabled=${!active || !canStreamSandbox}
            onClick=${() => setReconnectToken((n) => n + 1)}
          >
            재연결
          </button>
          <button
            type="button"
            className="btn-ghost kst-btn"
            aria-pressed=${ansiEnabled ? 'true' : 'false'}
            data-testid="kst-ansi-toggle"
            onClick=${() => setAnsiEnabled((v) => !v)}
          >
            ${ansiEnabled ? 'ANSI' : 'Plain'}
          </button>
          <button
            type="button"
            className="btn-ghost kst-btn"
            aria-pressed=${autoScroll ? 'true' : 'false'}
            data-testid="kst-autoscroll-toggle"
            onClick=${() => (autoScroll ? setAutoScroll(false) : jumpToBottom())}
          >
            자동 스크롤
          </button>
          <button
            type="button"
            className="btn-ghost kst-btn"
            data-testid="kst-copy-btn"
            disabled=${filteredLines.length === 0}
            onClick=${() => void handleCopyOutput()}
          >
            복사
          </button>
          <button
            type="button"
            className="btn-ghost kst-btn"
            data-testid="kst-clear-btn"
            disabled=${termState.lines.length === 0}
            onClick=${handleClearBuffer}
          >
            지우기
          </button>
        </div>
      </div>

      <!-- Active command bar -->
      ${termState.activeCommand && html`
        <div className="kst-cmd-bar mono" data-testid="kst-active-command">
          <span className="kst-cmd-prompt">$</span>
          <span className="kst-cmd-text" title=${termState.activeCommand.command}>${termState.activeCommand.command}</span>
          ${termState.activeCommand.cwd && html`
            <span className="kst-cmd-cwd" title=${termState.activeCommand.cwd}>${termState.activeCommand.cwd}</span>
          `}
        </div>
      `}

      <!-- Filter & Height controls -->
      <div className="kst-toolbar">
        <div className="kst-seg" role="group" aria-label="스트림 필터">
          ${(['all', 'stdout', 'stderr'] as const).map((mode) => html`
            <button
              key=${mode}
              type="button"
              className="kst-seg-btn"
              aria-pressed=${streamFilter === mode ? 'true' : 'false'}
              data-testid=${`kst-filter-${mode}`}
              onClick=${() => setStreamFilter(mode)}
            >
              ${mode === 'all' ? '전체' : mode}
            </button>
          `)}
        </div>

        <input
          type="search"
          className="kp-input kst-search"
          aria-label="터미널 출력 필터"
          placeholder="출력 필터…"
          value=${textFilter}
          data-testid="kst-text-filter"
          onInput=${(e: SyntheticEvent) => setTextFilter((e.currentTarget as HTMLInputElement).value)}
        />

        ${!props.inVmDialog && html`<div className="kst-seg" role="group" aria-label="터미널 높이 프리셋">
          ${(['compact', 'standard', 'tall'] as const).map((preset) => html`
            <button
              key=${preset}
              type="button"
              className="kst-seg-btn"
              aria-pressed=${heightPreset === preset ? 'true' : 'false'}
              data-testid=${`kst-height-${preset}`}
              onClick=${() => setHeightPreset(preset)}
            >
              ${preset === 'compact' ? 'Compact' : preset === 'standard' ? 'Standard' : 'Tall'}
            </button>
          `)}
        </div>`}
      </div>

      <!-- Honest gap / ring-buffer drop warning banner -->
      ${showGapBanner && html`
        <div className="kst-gap-banner" role="status" data-testid="kst-gap-banner">
          <strong>일부 실시간 출력이 서버 링 버퍼에서 누락되었습니다.</strong>
          <span>
            ${[
              termState.gap.missingCount && termState.gap.missingCount > 0
                ? `누락 이벤트 ${termState.gap.missingCount}건${termState.gap.missingFromSeq != null && termState.gap.missingToSeq != null ? ` (seq ${termState.gap.missingFromSeq}–${termState.gap.missingToSeq})` : ''}`
                : null,
              termState.gap.firstRetainedSeq != null && termState.gap.firstRetainedSeq > 1
                ? `초기 seq 1–${termState.gap.firstRetainedSeq - 1} 생략`
                : null,
              termState.gap.bytesDroppedStdout > 0
                ? `stdout ${termState.gap.bytesDroppedStdout.toLocaleString()}B 드롭`
                : null,
              termState.gap.bytesDroppedStderr > 0
                ? `stderr ${termState.gap.bytesDroppedStderr.toLocaleString()}B 드롭`
                : null,
            ].filter(Boolean).join(' · ')}
          </span>
        </div>
      `}

      <!-- Terminal viewport -->
      <div className="kst-viewport-wrap">
        <div
          ref=${viewportRef}
          className="kst-viewport mono"
          style=${{ height: `${HEIGHT_PRESET_PX[heightPreset]}px` }}
          data-testid="kst-viewport"
          onScroll=${handleViewportScroll}
        >
          ${termState.headDroppedCount > 0 && html`
            <div className="kst-head-drop" data-testid="kst-head-drop-notice">
              앞부분 ${termState.headDroppedCount.toLocaleString()}줄이 메모리 보호를 위해 생략되었습니다 (최대 ${MAX_TERMINAL_LINES.toLocaleString()}줄 유지).
            </div>
          `}

          ${filteredLines.length === 0
            ? html`
                <div className="kst-empty" data-testid="kst-empty-state">
                  ${termState.lines.length > 0
                    ? '현재 필터와 일치하는 출력 줄이 없습니다.'
                    : connStatus === 'paused'
                      ? (pausedReason ?? '실시간 출력 스트림이 일시정지되었습니다.')
                      : termState.noTask
                        ? '실행 중인 명령이 없습니다. 지난 기록은 아래 도구 호출에 있습니다.'
                        : connStatus === 'connecting'
                          ? '실시간 샌드박스 출력 스트림에 연결 중…'
                          : '실시간 출력이 없습니다. 지난 기록은 아래 도구 호출에 있습니다.'}
                </div>
              `
            : filteredLines.map((line) => {
                if (line.stream === 'cmd') {
                  return html`
                    <div key=${line.id} className="kst-line kst-line--cmd">
                      <span className="kst-prompt" aria-hidden="true">$</span>
                      <span className="kst-line-text">${stripAnsi(line.text)}</span>
                    </div>
                  `
                }
                if (line.stream === 'status') {
                  const tone = line.exitOk === true ? 'ok' : line.exitOk === false ? 'bad' : 'idle'
                  return html`
                    <div key=${line.id} className="kst-line kst-line--status">
                      <span className="kst-exit-pill" data-tone=${tone}>${line.text}</span>
                    </div>
                  `
                }
                return html`
                  <div
                    key=${line.id}
                    className=${`kst-line ${line.stream === 'stderr' ? 'kst-line--stderr' : line.stream === 'system' ? 'kst-line--system' : 'kst-line--stdout'}`}
                  >
                    <span className="kst-line-text">${renderAnsiSpans(line.text, ansiEnabled)}</span>
                  </div>
                `
              })}
        </div>

        ${!autoScroll && filteredLines.length > 0 && html`
          <button
            type="button"
            className="kst-jump-bottom"
            data-testid="kst-jump-bottom"
            onClick=${jumpToBottom}
          >
            ↓ 최신으로
          </button>
        `}
      </div>

      <!-- Default-collapsed Host Container / VM Logs disclosure -->
      ${canStreamSandbox && !props.inVmDialog && html`<details
        className="ap-disclosure kst-host-logs"
        data-testid="kst-host-logs-disclosure"
        open=${hostLogsOpen}
        onToggle=${handleToggleHostLogs}
      >
        <summary className="ap-disclosure-trigger">
          <span>Host Container / VM Logs (tail 200)</span>
          <span className="kst-host-logs-hint mono">
            ${hostLogsData ? hostLogsData.state : '펼쳐서 조회'}
          </span>
        </summary>
        <div className="ap-disclosure-body kst-host-logs-body" data-testid="kst-host-logs-body">
          <div className="kst-host-logs-bar">
            <span className="kp-roster-sub">
              ${hostLogsData?.backend ? `backend: ${hostLogsData.backend}` : '로컬 호스트 런타임 로그'}
            </span>
            <button
              type="button"
              className="btn-ghost kst-btn"
              disabled=${hostLogsLoading}
              data-testid="kst-host-logs-refresh"
              onClick=${() => void loadHostLogs()}
            >
              ${hostLogsLoading ? '불러오는 중…' : '새로고침'}
            </button>
          </div>

          ${hostLogsError && html`
            <div className="kst-host-logs-msg" role="status">${hostLogsError}</div>
          `}

          ${hostLogsData && (hostLogsData.state === 'no_instance' || hostLogsData.state === 'no_local_stream') && html`
            <div className="kst-host-logs-msg" data-testid="kst-host-logs-reason" role="status">
              <strong className="mono">${hostLogsData.state}</strong>
              ${hostLogsData.reason
                ? ` · ${hostLogsData.reason}`
                : hostLogsData.state === 'no_instance'
                  ? ' · 현재 실행 중인 컨테이너/VM 인스턴스가 없습니다.'
                  : ' · 이 Keeper 프로필은 로컬 호스트 로그 스트림을 사용하지 않습니다.'}
            </div>
          `}

          ${hostLogsData && hostLogsData.instances.map((inst) => html`
            <div key=${inst.instanceId} className="kst-host-instance" data-testid="kst-host-log-instance">
              <div className="kst-host-instance-head mono">
                <span>${inst.instanceName}</span>
                ${inst.running !== null && html`
                  <span className="kp-pill" data-tone=${inst.running ? 'ok' : 'default'}>
                    ${inst.running ? 'running' : 'stopped'}
                  </span>
                `}
              </div>
              ${inst.error && html`<div className="kst-host-logs-msg">${inst.error}</div>`}
              ${inst.stdout && html`
                <div className="kst-host-stream-label">stdout</div>
                <pre className="kst-host-pre mono" tabIndex=${0} role="region" aria-label="표준 출력">${stripAnsi(inst.stdout)}</pre>
              `}
              ${inst.stderr && html`
                <div className="kst-host-stream-label kst-host-stream-label--err">stderr</div>
                <pre className="kst-host-pre kst-host-pre--err mono" tabIndex=${0} role="region" aria-label="표준 오류">${stripAnsi(inst.stderr)}</pre>
              `}
              ${!inst.stdout && !inst.stderr && !inst.error && html`
                <div className="kp-roster-sub">출력 없음</div>
              `}
            </div>
          `)}
        </div>
      </details>`}
    </section>
  `
}
