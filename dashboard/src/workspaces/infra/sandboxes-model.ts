/**
 * Infra > Sandboxes: what the tab reads from GET /api/v1/infra/sandboxes, and
 * the words it shows for it.
 *
 * Everything here is pure. The writer is
 * lib/server/server_dashboard_http_infra_sandboxes.ml, and each code is read
 * into the set that file writes. A code this build does not know keeps its raw
 * text and is shown as that text in a warning tone, never as a known state.
 */

import {
  expectOptionalRecordArrayField,
  expectRequiredRecordField,
  expectWireRecord,
  isJsonRecord,
  readCode,
  type CodeRead,
} from '../../lib/wire-decode'

const READ = 'GET /api/v1/infra/sandboxes'

// ── Codes the server writes ─────────────────────────────────────────────

const PROBE_KINDS = ['fresh', 'warming', 'stale', 'error'] as const
const SHIM_STATUSES = ['matched', 'mismatch', 'undeclared', 'unavailable'] as const
const GUEST_PRESENCES = ['present', 'absent', 'probe_pending', 'unavailable'] as const
const SOCKET_STATUSES = ['socket_present', 'socket_absent', 'non_socket', 'unreadable'] as const
/** `Keeper_microvm_backend.to_string`, or `unresolved` when the host has no default backend. */
const MICROVM_BACKENDS = ['apple_container', 'microsandbox', 'nerdctl_kata', 'unresolved'] as const
const NETWORK_MODES = ['none', 'inherit', 'policy'] as const
const REACHABILITIES = ['probe_pending', 'reachable', 'unreachable'] as const
const BINDING_STATES = ['unbound'] as const
const VOLUME_GC_OUTCOMES = ['reported', 'skipped', 'failed'] as const
/** A Keeper whose TOML would not load comes as `keeper:<name>`, one string.
 *  It reads as an unknown scope and shows as written. */
const UNOBSERVED_SCOPES = ['tool_metrics', 'apple_container', 'remote_ssh_endpoints', 'remote_ssh_sessions'] as const
/** Every other reason is the server's own error text. */
const UNOBSERVED_REASONS = ['ssh_active_sessions_unreported'] as const

type ProbeKind = typeof PROBE_KINDS[number]
type ShimStatus = typeof SHIM_STATUSES[number]
type GuestPresence = typeof GUEST_PRESENCES[number]
type SocketStatus = typeof SOCKET_STATUSES[number]
type MicroVmBackend = typeof MICROVM_BACKENDS[number]
type NetworkMode = typeof NETWORK_MODES[number]
type ReachabilityCode = typeof REACHABILITIES[number]
type BindingState = typeof BINDING_STATES[number]
type VolumeGcOutcome = typeof VOLUME_GC_OUTCOMES[number]
type UnobservedScope = typeof UNOBSERVED_SCOPES[number]
type UnobservedReason = typeof UNOBSERVED_REASONS[number]

// ── The decoded read ────────────────────────────────────────────────────

export interface ProbeState {
  readonly kind: CodeRead<ProbeKind>
  /** Unix seconds. */
  readonly measuredAt: number | null
  readonly error: string | null
}

export interface ShimParity {
  readonly status: CodeRead<ShimStatus>
  readonly buildIdentity: string | null
  readonly shimIdentity: string | null
  readonly serverIdentity: string | null
  readonly detail: string | null
}

export interface AgentSocket {
  readonly status: CodeRead<SocketStatus>
  readonly pathBasename: string | null
  readonly fileKind: string | null
}

export interface MicroVmGuest {
  readonly keeper: string | null
  readonly guestName: string | null
  readonly presence: CodeRead<GuestPresence>
  /** Null when the row has no `agent_socket`. */
  readonly socket: AgentSocket | null
  /** Null when the row has no `shim_parity`. */
  readonly shim: ShimParity | null
  readonly backend: CodeRead<MicroVmBackend>
  readonly network: CodeRead<NetworkMode>
  readonly cpus: number | null
  readonly memoryMib: number | null
}

export interface Reachability {
  readonly status: CodeRead<ReachabilityCode>
  readonly rttMs: number | null
  readonly detail: string | null
}

export interface SshPool {
  readonly name: string | null
  readonly host: string | null
  readonly port: number | null
  readonly user: string | null
  readonly remoteRoot: string | null
  readonly maxSessions: number | null
  /** The server does not count these yet and sends null. */
  readonly activeSessions: number | null
  /** Null when the row has no `reachability`. */
  readonly reachability: Reachability | null
  /** The Keepers bound to the pool's endpoint, each once. Null when the row
   *  has no `keeper_sessions`. */
  readonly keepers: readonly string[] | null
}

export interface UnboundKeeper {
  readonly keeper: string | null
  readonly binding: CodeRead<BindingState>
  readonly endpoint: string | null
}

export interface DockerKeeper {
  readonly keeper: string | null
  readonly network: CodeRead<NetworkMode>
}

export interface VolumeGcCounts {
  readonly kept: number | null
  readonly reclaimCandidates: number | null
  readonly reclaimed: number | null
  readonly reclaimFailed: number | null
}

export interface VolumeGcReport {
  readonly outcome: CodeRead<VolumeGcOutcome>
  /** Unix seconds of the pass. */
  readonly observedAt: number | null
  /** Why a pass was skipped or failed, in the server's words. */
  readonly reason: string | null
  /** What a reported pass counted; null for any other outcome. */
  readonly counts: VolumeGcCounts | null
}

export interface Unobserved {
  readonly scope: CodeRead<UnobservedScope>
  readonly reason: CodeRead<UnobservedReason>
}

export interface SandboxFleet {
  readonly probe: ProbeState
  /** Keepers bound to a configured SSH endpoint, as the server counted them. */
  readonly sshKeepers: number | null
  readonly shim: ShimParity
  readonly guests: readonly MicroVmGuest[]
  readonly pools: readonly SshPool[]
  readonly unbound: readonly UnboundKeeper[]
  readonly docker: readonly DockerKeeper[]
  readonly volumeGc: VolumeGcReport | null
  /** The report as the server sent it, for the raw view. */
  readonly volumeGcRaw: Record<string, unknown> | null
  /** Decoded by the host storage card. */
  readonly hostStorage: Record<string, unknown> | null
  readonly unobserved: readonly Unobserved[]
}

export type SandboxFleetRead = SandboxFleet | { readonly observation: 'pending' }

function text(raw: unknown): string | null {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  return trimmed === '' ? null : trimmed
}

function finite(raw: unknown): number | null {
  return typeof raw === 'number' && Number.isFinite(raw) ? raw : null
}

function record(raw: unknown): Record<string, unknown> | null {
  return isJsonRecord(raw) ? raw : null
}

/** Each name once, in the order first seen; blank names dropped. */
function distinctNames(values: readonly unknown[]): readonly string[] {
  const seen = new Set<string>()
  for (const value of values) {
    const name = text(value)
    if (name !== null) seen.add(name)
  }
  return [...seen]
}

function decodeShim(raw: Record<string, unknown>): ShimParity {
  return {
    status: readCode(raw.status, SHIM_STATUSES),
    buildIdentity: text(raw.build_identity),
    shimIdentity: text(raw.shim_identity),
    serverIdentity: text(raw.server_identity),
    detail: text(raw.detail),
  }
}

function decodeGuest(raw: Record<string, unknown>): MicroVmGuest {
  const socket = record(raw.agent_socket)
  const shim = record(raw.shim_parity)
  const size = record(raw.guest_size)
  return {
    keeper: text(raw.keeper),
    guestName: text(raw.guest_name),
    presence: readCode(raw.presence, GUEST_PRESENCES),
    socket: socket === null
      ? null
      : {
          status: readCode(socket.status, SOCKET_STATUSES),
          pathBasename: text(socket.path_basename),
          fileKind: text(socket.file_kind),
        },
    shim: shim === null ? null : decodeShim(shim),
    backend: readCode(raw.backend, MICROVM_BACKENDS),
    network: readCode(raw.network_mode, NETWORK_MODES),
    cpus: size === null ? null : finite(size.cpus),
    memoryMib: size === null ? null : finite(size.memory_mib),
  }
}

function decodePool(raw: Record<string, unknown>): SshPool {
  const reach = record(raw.reachability)
  const sessions: readonly unknown[] | null = Array.isArray(raw.keeper_sessions) ? raw.keeper_sessions : null
  return {
    name: text(raw.pool_name),
    host: text(raw.host),
    port: finite(raw.port),
    user: text(raw.unix_user),
    remoteRoot: text(raw.remote_root),
    maxSessions: finite(raw.max_sessions),
    activeSessions: finite(raw.active_sessions),
    reachability: reach === null
      ? null
      : { status: readCode(reach.status, REACHABILITIES), rttMs: finite(reach.rtt_ms), detail: text(reach.detail) },
    keepers: sessions === null ? null : distinctNames(sessions.map((session) => record(session)?.keeper)),
  }
}

function decodeVolumeGc(raw: Record<string, unknown>): VolumeGcReport {
  const outcome = readCode(raw.outcome, VOLUME_GC_OUTCOMES)
  const summary = record(record(raw.answer)?.summary)
  const reported = outcome.kind === 'known' && outcome.code === 'reported'
  return {
    outcome,
    observedAt: finite(raw.observed_at),
    reason: text(raw.reason),
    counts: reported && summary !== null
      ? {
          kept: finite(summary.kept),
          reclaimCandidates: finite(summary.reclaim_candidates),
          reclaimed: finite(summary.reclaimed),
          reclaimFailed: finite(summary.reclaim_failed),
        }
      : null,
  }
}

/**
 * The fleet answer. A list that is not a list of objects fails the read and
 * the error names the list; a field missing from a row reads as not reported.
 */
export function decodeSandboxFleet(raw: unknown): SandboxFleetRead {
  const rec = expectWireRecord(raw, READ)
  if (rec.observation === 'pending' && Object.keys(rec).length === 1) return { observation: 'pending' }
  const probe = expectRequiredRecordField(rec, 'probe_state', READ)
  const summary = expectRequiredRecordField(rec, 'summary', READ)
  const shim = expectRequiredRecordField(rec, 'shim_parity', READ)
  const rows = (field: string) => expectOptionalRecordArrayField<Record<string, unknown>>(rec, field, READ)
  const guests = rows('microvm_guests')
  const pools = rows('ssh_pools')
  const docker = rows('docker_keepers')
  const unbound = rows('ssh_unbound_keepers')
  const unobserved = rows('unobserved_reasons')
  const volumeGcRaw = record(rec.volume_gc_report)
  return {
    probe: {
      kind: readCode(probe.kind, PROBE_KINDS),
      measuredAt: finite(probe.measured_at_unix),
      error: text(probe.error),
    },
    sshKeepers: finite(summary.ssh_keepers),
    shim: decodeShim(shim),
    guests: guests.map(decodeGuest),
    pools: pools.map(decodePool),
    unbound: unbound.map((row) => ({
      keeper: text(row.keeper),
      binding: readCode(row.binding_state, BINDING_STATES),
      endpoint: text(row.remote_endpoint),
    })),
    docker: docker.map((row) => ({ keeper: text(row.keeper), network: readCode(row.network_mode, NETWORK_MODES) })),
    volumeGc: volumeGcRaw === null ? null : decodeVolumeGc(volumeGcRaw),
    volumeGcRaw,
    hostStorage: record(rec.host_storage),
    unobserved: unobserved.map((row) => ({
      scope: readCode(row.scope, UNOBSERVED_SCOPES),
      reason: readCode(row.reason, UNOBSERVED_REASONS),
    })),
  }
}

// ── Words ───────────────────────────────────────────────────────────────

export type Tone = 'ok' | 'info' | 'idle' | 'warn' | 'bad' | 'muted'

/** What the screen shows for a code: words, a tone, and the code as the
 *  server wrote it, for a tooltip. */
export interface Word {
  readonly text: string
  readonly tone: Tone
  /** Null when the server sent no code. */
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

/** Rows with equal keys show the same words in the same tone. */
export function wordKey(word: Word): string {
  return `${word.tone} ${word.text}`
}

const PROBE_WORDS: Record<ProbeKind, Wording> = {
  fresh: { text: '최신 측정', tone: 'ok' },
  warming: { text: '첫 측정 중', tone: 'info' },
  stale: { text: '오래된 측정', tone: 'warn' },
  error: { text: '측정 실패', tone: 'bad' },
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

const PRESENCE_WORDS: Record<GuestPresence, Wording> = {
  present: { text: '실행 중', tone: 'ok' },
  probe_pending: { text: '확인 중', tone: 'info' },
  absent: { text: '꺼짐', tone: 'idle' },
  unavailable: { text: '확인 못 함', tone: 'warn' },
}

export function presenceWord(guest: MicroVmGuest): Word {
  return wordOf(guest.presence, PRESENCE_WORDS, NOT_REPORTED)
}

/** A socket file that exists does not prove the agent answers, so it is not
 *  drawn as healthy. */
const SOCKET_WORDS: Record<SocketStatus, Wording> = {
  socket_present: { text: '소켓 경로 존재', tone: 'muted' },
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
  inherit: { text: '호스트 네트워크', tone: 'muted' },
  policy: { text: '허용 목록 네트워크', tone: 'muted' },
}

export function networkWord(network: CodeRead<NetworkMode>): Word {
  return wordOf(network, NETWORK_WORDS, `네트워크 ${NOT_REPORTED}`)
}

/** Backend, size and network on one line, e.g. "Apple 컨테이너 · 2코어 ·
 *  2048MiB · 호스트 네트워크". The codes go to the tooltip. */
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

// ── MicroVM running bar ─────────────────────────────────────────────────

export interface Segment {
  readonly word: Word
  readonly count: number
}

const PRESENCE_ORDER: Record<GuestPresence, number> = { present: 0, probe_pending: 1, absent: 2, unavailable: 3 }
const UNKNOWN_PRESENCE_ORDER = 4
const ABSENT_PRESENCE_ORDER = 5

function presenceOrder(read: CodeRead<GuestPresence>): number {
  switch (read.kind) {
    case 'known': return PRESENCE_ORDER[read.code]
    case 'unknown': return UNKNOWN_PRESENCE_ORDER
    case 'absent': return ABSENT_PRESENCE_ORDER
  }
}

/** The guests counted by state for the "n / m" bar, running first. */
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
  return guests.filter((guest) => guest.presence.kind === 'known' && guest.presence.code === 'present').length
}
