/**
 * Infra > Sandboxes: the words the tab shows for what sandboxes-model.ts reads,
 * and the counts behind the MicroVM bar.
 *
 * Everything here is pure. A code this build does not know is shown as the
 * server wrote it, in a warning tone, never as a known state.
 */

import type { CodeRead } from '../../lib/wire-decode'
import type {
  BindingState,
  GuestPresence,
  MicroVmBackend,
  MicroVmGuest,
  NetworkMode,
  ProbeKind,
  ProbeState,
  Reachability,
  ReachabilityCode,
  SandboxFleet,
  ShimParity,
  ShimStatus,
  SocketStatus,
  SshPool,
  UnboundKeeper,
  Unobserved,
  UnobservedReason,
  UnobservedScope,
  VolumeGcOutcome,
  VolumeGcReport,
} from './sandboxes-model'

export type Tone = 'ok' | 'info' | 'idle' | 'warn' | 'bad' | 'muted'

/** What the screen shows for a code: words, a tone, and a tooltip with the
 *  code as the server wrote it or the detail behind the words. */
export interface Word {
  readonly text: string
  readonly tone: Tone
  /** Null when there is nothing behind the words. */
  readonly raw: string | null
}

interface Wording {
  readonly text: string
  readonly tone: Tone
}

const NOT_REPORTED = '미보고'

function wordOf<K extends string>(read: CodeRead<K>, wordings: Readonly<Record<K, Wording>>, absentText: string): Word {
  switch (read.kind) {
    case 'known': return { ...wordings[read.code], raw: read.code }
    case 'unknown': return { text: read.raw, tone: 'warn', raw: read.raw }
    case 'absent': return { text: absentText, tone: 'muted', raw: null }
  }
}

/** Rows with equal keys show the same words, tone and tooltip, so a column
 *  folded on this key drops no row's own detail. */
export function wordKey(word: Word): string {
  return JSON.stringify([word.tone, word.text, word.raw])
}

const PROBE_WORDS: Record<ProbeKind, Wording> = {
  fresh: { text: '최신 측정', tone: 'ok' },
  warming: { text: '첫 측정 중', tone: 'info' },
  stale: { text: '오래된 측정', tone: 'warn' },
  error: { text: '측정 실패', tone: 'bad' },
}

/** The word for a probe kind as the wire spells it; the kind itself where it has none. */
export function probeKindWord(kind: string): string {
  return Object.hasOwn(PROBE_WORDS, kind) ? PROBE_WORDS[kind as ProbeKind].text : kind
}

export function probeWord(probe: ProbeState): Word {
  return wordOf(probe.kind, PROBE_WORDS, `측정 상태 ${NOT_REPORTED}`)
}

const SHIM_WORDS: Record<ShimStatus, Wording> = {
  matched: { text: '일치', tone: 'ok' },
  mismatch: { text: '불일치', tone: 'bad' },
  undeclared: { text: '빌드 표시 없음', tone: 'idle' },
  unavailable: { text: '확인 못 함', tone: 'warn' },
}

/** Without "Shim": the column header and the section title say it. */
export function shimWord(shim: ShimParity | null): Word {
  return wordOf(shim === null ? { kind: 'absent' } : shim.status, SHIM_WORDS, NOT_REPORTED)
}

/** A shim that differs from the server, or that could not be checked, is
 *  something to act on. One that declares no build is not. */
export function shimNeedsAction(shim: ShimParity): boolean {
  switch (shim.status.kind) {
    case 'known':
      return shim.status.code === 'mismatch' || shim.status.code === 'unavailable'
    case 'unknown': return true
    case 'absent': return false
  }
}

/** The container list keeps stopped containers, so a listed guest is
 *  running, stopped, or `present`: listed in a state the list does not name
 *  as either, which says it exists and not whether it runs. */
const PRESENCE_WORDS: Record<GuestPresence, Wording> = {
  running: { text: '실행 중', tone: 'ok' },
  stopped: { text: '멈춤', tone: 'idle' },
  present: { text: '컨테이너 있음', tone: 'muted' },
  probe_pending: { text: '확인 중', tone: 'info' },
  absent: { text: '컨테이너 없음', tone: 'idle' },
  unavailable: { text: '확인 못 함', tone: 'warn' },
}

export function presenceWord(guest: MicroVmGuest): Word {
  return wordOf(guest.presence, PRESENCE_WORDS, NOT_REPORTED)
}

/** A socket file that exists does not prove the agent answers, so it is not
 *  drawn as healthy. */
const SOCKET_WORDS: Record<SocketStatus, Wording> = {
  socket_present: { text: '소켓 파일 있음', tone: 'muted' },
  socket_absent: { text: '소켓 없음', tone: 'muted' },
  non_socket: { text: '소켓이 아닌 파일', tone: 'bad' },
  unreadable: { text: '소켓 확인 못 함', tone: 'warn' },
}

export function socketWord(guest: MicroVmGuest): Word {
  return wordOf(guest.socket === null ? { kind: 'absent' } : guest.socket.status, SOCKET_WORDS, `소켓 ${NOT_REPORTED}`)
}

const BACKEND_WORDS: Record<MicroVmBackend, Wording> = {
  apple_container: { text: 'Apple 컨테이너', tone: 'muted' },
  microsandbox: { text: 'Microsandbox', tone: 'muted' },
  nerdctl_kata: { text: 'nerdctl Kata', tone: 'muted' },
  unresolved: { text: '백엔드 없음', tone: 'warn' },
}

/** `policy` reaches only the hosts runtime.toml allows for the Keeper. */
const NETWORK_WORDS: Record<NetworkMode, Wording> = {
  none: { text: '네트워크 없음', tone: 'muted' },
  inherit: { text: '네트워크 제한 없음', tone: 'muted' },
  policy: { text: '허용 목록 네트워크', tone: 'muted' },
}

export function networkWord(network: CodeRead<NetworkMode>): Word {
  return wordOf(network, NETWORK_WORDS, `네트워크 ${NOT_REPORTED}`)
}

/** Backend, size and network on one line, e.g. "Apple 컨테이너 · 2코어 ·
 *  2048MiB · 네트워크 제한 없음". The codes go to the tooltip. */
export function guestSpecWord(guest: MicroVmGuest): Word {
  const backend = wordOf(guest.backend, BACKEND_WORDS, `백엔드 ${NOT_REPORTED}`)
  const network = networkWord(guest.network)
  const parts = [
    backend.text,
    ...(guest.cpus !== null ? [`${guest.cpus}코어`] : []),
    ...(guest.memoryMib !== null ? [`${guest.memoryMib}MiB`] : []),
    network.text,
  ]
  const raws = [
    ...(backend.raw !== null ? [`backend=${backend.raw}`] : []),
    ...(network.raw !== null ? [`network_mode=${network.raw}`] : []),
  ]
  const tone: Tone = backend.tone === 'warn' || network.tone === 'warn' ? 'warn' : 'muted'
  return { text: parts.join(' · '), tone, raw: raws.length > 0 ? raws.join(' · ') : null }
}

const RTT_DECIMAL_BELOW_MS = 10

export function formatRttMs(rtt: number): string {
  return rtt < RTT_DECIMAL_BELOW_MS ? `${rtt.toFixed(1)}ms` : `${Math.round(rtt)}ms`
}

function knownReachabilityWord(code: ReachabilityCode, reach: Reachability): Word {
  switch (code) {
    case 'reachable':
      return { text: reach.rttMs !== null ? formatRttMs(reach.rttMs) : '연결됨', tone: 'ok', raw: code }
    case 'unreachable':
      return { text: '연결 불가', tone: 'bad', raw: reach.detail ?? code }
    case 'probe_pending':
      return { text: '측정 중', tone: 'muted', raw: code }
  }
}

/** The round trip when the pool answered; otherwise why it did not. */
export function reachabilityWord(pool: SshPool): Word {
  const reach = pool.reachability
  if (reach === null) return { text: NOT_REPORTED, tone: 'muted', raw: null }
  const status = reach.status
  switch (status.kind) {
    case 'known': return knownReachabilityWord(status.code, reach)
    case 'unknown': return { text: status.raw, tone: 'warn', raw: status.raw }
    case 'absent': return { text: NOT_REPORTED, tone: 'muted', raw: null }
  }
}

/** "미보고 / 8": an active count the server does not send is not zero. */
export function sessionsText(pool: SshPool): string {
  return `${pool.activeSessions ?? NOT_REPORTED} / ${pool.maxSessions ?? '없음'}`
}

const SSH_DEFAULT_PORT = 22

export function formatSshHost(pool: SshPool): string {
  if (pool.host === null) return '없음'
  const user = pool.user !== null ? `${pool.user}@` : ''
  const port = pool.port !== null && pool.port !== SSH_DEFAULT_PORT ? `:${pool.port}` : ''
  return `${user}${pool.host}${port}`
}

const BINDING_WORDS: Record<BindingState, Wording> = {
  unbound: { text: '연결 안 됨', tone: 'warn' },
  endpoint_unknown: { text: '설정에 없는 엔드포인트', tone: 'bad' },
  catalog_unavailable: { text: '엔드포인트 설정을 읽지 못함', tone: 'warn' },
}

export function bindingWord(keeper: UnboundKeeper): Word {
  return wordOf(keeper.binding, BINDING_WORDS, NOT_REPORTED)
}

const SCOPE_WORDS: Record<UnobservedScope, Wording> = {
  tool_metrics: { text: '24시간 도구 지표', tone: 'warn' },
  apple_container: { text: 'Apple 컨테이너 목록', tone: 'warn' },
  remote_ssh_endpoints: { text: 'SSH 엔드포인트 설정', tone: 'warn' },
  remote_ssh_sessions: { text: 'SSH 활성 세션', tone: 'warn' },
}

export function scopeWord(item: Unobserved): Word {
  return wordOf(item.scope, SCOPE_WORDS, `범위 ${NOT_REPORTED}`)
}

const REASON_WORDS: Record<UnobservedReason, Wording> = {
  ssh_active_sessions_unreported: { text: '서버가 아직 세지 않습니다', tone: 'muted' },
}

export function reasonWord(item: Unobserved): Word {
  return wordOf(item.reason, REASON_WORDS, `이유 ${NOT_REPORTED}`)
}

const VOLUME_GC_WORDS: Record<VolumeGcOutcome, Wording> = {
  reported: { text: '점검함', tone: 'muted' },
  skipped: { text: '건너뜀', tone: 'muted' },
  failed: { text: '실패', tone: 'bad' },
}

/** One line for the last volume GC pass: what it counted, or why it did not. */
export function volumeGcWord(report: VolumeGcReport | null): Word {
  if (report === null) return { text: '서버가 켜진 뒤 아직 점검하지 않았습니다', tone: 'muted', raw: null }
  const outcome = wordOf(report.outcome, VOLUME_GC_WORDS, `결과 ${NOT_REPORTED}`)
  const counts = report.counts
  if (counts !== null) {
    const parts = [
      `회수 후보 ${counts.reclaimCandidates ?? NOT_REPORTED}`,
      `유지 ${counts.kept ?? NOT_REPORTED}`,
      ...(counts.reclaimed !== null && counts.reclaimed > 0 ? [`회수 ${counts.reclaimed}`] : []),
      ...(counts.reclaimFailed !== null && counts.reclaimFailed > 0 ? [`회수 실패 ${counts.reclaimFailed}`] : []),
    ]
    const tone: Tone = counts.reclaimFailed !== null && counts.reclaimFailed > 0 ? 'bad' : outcome.tone
    return { text: parts.join(' · '), tone, raw: outcome.raw }
  }
  return report.reason !== null ? { ...outcome, text: `${outcome.text} · ${report.reason}` } : outcome
}

// ── MicroVM container bar ───────────────────────────────────────────────

export interface Segment {
  readonly word: Word
  readonly count: number
}

const PRESENCE_ORDER: Record<GuestPresence, number> = {
  running: 0,
  stopped: 1,
  present: 2,
  probe_pending: 3,
  absent: 4,
  unavailable: 5,
}
const UNKNOWN_PRESENCE_ORDER = 6
const ABSENT_PRESENCE_ORDER = 7

function presenceOrder(read: CodeRead<GuestPresence>): number {
  switch (read.kind) {
    case 'known': return PRESENCE_ORDER[read.code]
    case 'unknown': return UNKNOWN_PRESENCE_ORDER
    case 'absent': return ABSENT_PRESENCE_ORDER
  }
}

/** The guests counted by state for the "n / m" bar, listed first. */
export function microVmSegments(guests: readonly MicroVmGuest[]): readonly Segment[] {
  const byKey = new Map<string, { readonly word: Word; readonly order: number; count: number }>()
  for (const guest of guests) {
    const word = presenceWord(guest)
    const key = wordKey(word)
    const entry = byKey.get(key)
    if (entry !== undefined) entry.count += 1
    else byKey.set(key, { word, order: presenceOrder(guest.presence), count: 1 })
  }
  return [...byKey.values()]
    .sort((a, b) => a.order - b.order || a.word.text.localeCompare(b.word.text))
    .map(({ word, count }) => ({ word, count }))
}

export function runningGuests(guests: readonly MicroVmGuest[]): number {
  return guests.filter((guest) => guest.presence.kind === 'known' && guest.presence.code === 'running').length
}

/** Whether the container list was read for a guest in this state. */
const PRESENCE_READ: Record<GuestPresence, boolean> = {
  running: true,
  stopped: true,
  present: true,
  absent: true,
  probe_pending: false,
  unavailable: false,
}

/** The running count is known once the container list was read for every
 *  guest. A guest still waiting for the first read, or one the list could not
 *  be read for, leaves the count unknown rather than zero. */
export function runningCountKnown(guests: readonly MicroVmGuest[]): boolean {
  return guests.every((guest) => guest.presence.kind === 'known' && PRESENCE_READ[guest.presence.code])
}

/** The server could not read the SSH endpoint settings, so it sent no pools
 *  and counted no Keepers in them: those counts are unknown, not zero. */
export function sshEndpointsUnread(fleet: SandboxFleet): boolean {
  return fleet.unobserved.some((item) => item.scope.kind === 'known' && item.scope.code === 'remote_ssh_endpoints')
}
