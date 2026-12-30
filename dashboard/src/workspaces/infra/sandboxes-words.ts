/**
 * Infra > Sandboxes: the words the tab shows for what sandboxes-model.ts reads,
 * and the MicroVM guests counted by state.
 *
 * Everything here is pure. A code this build does not know is shown as the
 * server wrote it, in a warning tone, never as a known state.
 */

import type { CodeRead } from '../../lib/wire-decode'
import { formatBinaryBytes } from './host-storage-card'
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

/** A mismatch without a server mark says so: that is why the two differ. */
function serverMark(shim: ShimParity): readonly string[] {
  if (shim.serverIdentity !== null) return [`서버 빌드 ${shim.serverIdentity}`]
  const mismatch = shim.status.kind === 'known' && shim.status.code === 'mismatch'
  return mismatch ? ['서버 빌드 표시 없음'] : []
}

/** The build marks the shim and the server declared. */
export function shimMarks(shim: ShimParity): readonly string[] {
  return [
    ...(shim.buildIdentity !== null ? [`빌드 ${shim.buildIdentity}`] : []),
    ...(shim.shimIdentity !== null ? [`Shim 빌드 ${shim.shimIdentity}`] : []),
    ...serverMark(shim),
  ]
}

/** An SSH server with another shim still runs commands, so the shim is to be
 *  replaced and nothing has failed. A shim that declares no build is not this
 *  server's either: the server's own declares one. */
const POOL_SHIM_TONES: Record<ShimStatus, Tone> = {
  matched: 'ok',
  mismatch: 'warn',
  undeclared: 'warn',
  unavailable: 'warn',
}

/** The shim an SSH server runs, by its own answer, with the build marks
 *  behind it. */
export function poolShimWord(pool: SshPool): Word {
  const { shim } = pool
  switch (shim.kind) {
    case 'answered': {
      const word = shimWord(shim.parity)
      const { status } = shim.parity
      const raw = [...(word.raw !== null ? [word.raw] : []), ...shimMarks(shim.parity)].join(' · ')
      return {
        text: word.text,
        tone: status.kind === 'known' ? POOL_SHIM_TONES[status.code] : word.tone,
        raw: raw === '' ? null : raw,
      }
    }
    case 'failed': return { text: '확인 못 함', tone: 'warn', raw: shim.detail ?? shim.kind }
    case 'not_asked': return { text: '확인 전', tone: 'muted', raw: shim.kind }
    case 'unknown': return { text: shim.raw, tone: 'warn', raw: shim.raw }
  }
}

/** The inventory keeps stopped guests, so a listed guest is
 *  running, stopped, or `present`: listed in a state the list does not name
 *  as either, which says it exists and not whether it runs. */
const PRESENCE_WORDS: Record<GuestPresence, Wording> = {
  running: { text: '실행 중', tone: 'ok' },
  stopped: { text: '멈춤', tone: 'idle' },
  present: { text: '게스트 있음', tone: 'muted' },
  probe_pending: { text: '확인 중', tone: 'info' },
  absent: { text: '게스트 없음', tone: 'idle' },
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
  firecracker: { text: 'Firecracker', tone: 'muted' },
  unresolved: { text: '백엔드 없음', tone: 'warn' },
}

/** `policy` reaches only the hosts runtime.toml allows for the Keeper. */
const NETWORK_WORDS: Record<NetworkMode, Wording> = {
  none: { text: '인터넷 막음', tone: 'muted' },
  inherit: { text: '인터넷 제한 없음', tone: 'muted' },
  policy: { text: '인터넷은 허용한 주소만', tone: 'muted' },
}

export function networkWord(network: CodeRead<NetworkMode>): Word {
  return wordOf(network, NETWORK_WORDS, `인터넷 접근 ${NOT_REPORTED}`)
}

/** Whether a row can change the internet access of its Keeper. The rows of these tell what the Keeper's file says. A
 *  Firecracker row tells what its running guest has, and opening that one needs a network that the operator made first.
 *  Microsandbox starts with no internet only. */
const INTERNET_FROM_THE_ROW: Record<MicroVmBackend, boolean> = {
  apple_container: true,
  nerdctl_kata: true,
  firecracker: false,
  microsandbox: false,
  unresolved: false,
}

/** The choices of internet access that a row offers, and none where it only tells. An allowed list needs its addresses,
 *  which stand in the Keeper's settings, so a row offers it only where it is in use. `backend` is null for Docker. */
export function internetChoices(now: NetworkMode, backend: MicroVmGuest['backend'] | null): readonly NetworkMode[] {
  if (backend !== null && !(backend.kind === 'known' && INTERNET_FROM_THE_ROW[backend.code])) return []
  return now === 'policy' ? ['none', 'inherit', 'policy'] : ['none', 'inherit']
}

/** Backend and size on one line, e.g. "Apple 컨테이너 · 2코어 · 2048MiB". The code goes to the tooltip. */
export function guestSpecWord(guest: MicroVmGuest): Word {
  const backend = wordOf(guest.backend, BACKEND_WORDS, `백엔드 ${NOT_REPORTED}`)
  const parts = [
    backend.text,
    ...(guest.cpus !== null ? [`${guest.cpus}코어`] : []),
    ...(guest.memoryMib !== null ? [`${guest.memoryMib}MiB`] : []),
  ]
  return { ...backend, text: parts.join(' · ') }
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

const SSH_DEFAULT_PORT = 22

export function formatSshHost(pool: SshPool): string {
  if (pool.host === null) return '없음'
  const user = pool.user !== null ? `${pool.user}@` : ''
  const port = pool.port !== null && pool.port !== SSH_DEFAULT_PORT ? `:${pool.port}` : ''
  return `${user}${pool.host}${port}`
}

const BINDING_WORDS: Record<BindingState, Wording> = {
  unbound: { text: '고르지 않음', tone: 'warn' },
  endpoint_unknown: { text: '설정에 없는 서버', tone: 'bad' },
  catalog_unavailable: { text: 'SSH 서버 설정을 읽지 못함', tone: 'warn' },
}

export function bindingWord(keeper: UnboundKeeper): Word {
  return wordOf(keeper.binding, BINDING_WORDS, NOT_REPORTED)
}

const SCOPE_WORDS: Record<UnobservedScope, Wording> = {
  tool_metrics: { text: '24시간 도구 지표', tone: 'warn' },
  apple_container: { text: 'Apple 컨테이너 목록', tone: 'warn' },
  firecracker: { text: 'Firecracker 게스트 목록', tone: 'warn' },
  remote_ssh_endpoints: { text: 'SSH 서버 설정', tone: 'warn' },
  remote_ssh_sessions: { text: 'SSH 활성 세션', tone: 'warn' },
}

export function scopeWord(item: Unobserved): Word {
  return wordOf(item.scope, SCOPE_WORDS, `범위 ${NOT_REPORTED}`)
}

/** Whether this screen draws something from what the server could not read. The
 *  open SSH sessions, which the server never counts, and the tool counts are
 *  not on it. An inventory matters only to guests on that backend. */
export function missingHere(item: Unobserved, fleet: SandboxFleet): boolean {
  if (item.scope.kind !== 'known') return true
  const scope = item.scope.code
  switch (scope) {
    case 'tool_metrics':
    case 'remote_ssh_sessions': return false
    case 'apple_container':
    case 'firecracker': return fleet.guests.some(guest => guest.backend.kind === 'known' && guest.backend.code === scope)
    case 'remote_ssh_endpoints': return true
  }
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
      `지울 수 있는 것 ${counts.reclaimCandidates ?? NOT_REPORTED}`,
      `남겨 둘 것 ${counts.kept ?? NOT_REPORTED}`,
      ...(counts.reclaimed !== null && counts.reclaimed > 0 ? [`지움 ${counts.reclaimed}`] : []),
      ...(counts.reclaimFailed !== null && counts.reclaimFailed > 0 ? [`지우지 못함 ${counts.reclaimFailed}`] : []),
    ]
    const tone: Tone = counts.reclaimFailed !== null && counts.reclaimFailed > 0 ? 'bad' : outcome.tone
    return { text: parts.join(' · '), tone, raw: outcome.raw }
  }
  return report.reason !== null ? { ...outcome, text: `${outcome.text} · ${report.reason}` } : outcome
}

/** Keep the gap visible before any measured subtotal. */
export function leftVolumesWord(report: VolumeGcReport | null): Word | null {
  const left = report?.leftVolumes ?? null
  if (left === null) return null
  if (left.kind === 'not_read') return { text: `옛 볼륨을 읽지 못함 · ${left.reason}`, tone: 'warn', raw: null }
  const partial = left.kind === 'partial'
  const parts = partial ? [`옛 볼륨 전체 수 모름 · Keeper ${left.recordsNotRead}개 기록을 읽지 못함`] : []
  if (left.observed !== null) {
    const { count, sizeBytes, sizeUnknown } = left.observed
    parts.push(partial ? `확인한 옛 볼륨 ${count}개` : `여기서 쓰지 않는 옛 볼륨 ${count}개`)
    if (count > sizeUnknown) parts.push(formatBinaryBytes(sizeBytes))
    if (sizeUnknown > 0) parts.push(`크기 모름 ${sizeUnknown}개`)
  }
  return { text: parts.join(' · '), tone: partial ? 'warn' : 'muted', raw: null }
}

// ── MicroVM guests by state ───────────────────────────────────────────────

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

/** The guests counted by state, those that run first. */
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
