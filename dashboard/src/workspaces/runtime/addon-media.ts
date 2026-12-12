/** Optional media controls on the local, private Lane operator port. */
import { authSession, canAccessAdmin, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { isRecord, isStringArray } from '../../lib/type-guards'
import type { LaneAddonInstanceRow } from './types'
import { listenerPage, listenerReceipt, type ListenerMessage, type ListenerPage } from './addon-listener'

const path = '/api/v1/lane-addons/operator'

export function mediaCandidate(instance: LaneAddonInstanceRow): boolean {
  return instance.runtime_presence === 'live'
    && (instance.phase.kind === 'attached' || instance.phase.kind === 'observing')
    && !!instance.incarnation && !!instance.instance_id
    && instance.package?.ui_category === 'voice_media'
    && isRecord(instance.package.outputs) && Object.hasOwn(instance.package.outputs, 'playback')
}

function sameOrigin(): boolean {
  try {
    return new URL(resolveWorkspaceUrl(path), location.href).origin === location.origin
  } catch {
    return false
  }
}

function playerTools(raw: Record<string, unknown>): readonly string[] {
  if (!isRecord(raw.schema) || !isRecord(raw.schema.properties)) return []
  const tool = raw.schema.properties.tool
  return isRecord(tool) && tool.type === 'string' && isStringArray(tool.enum) ? tool.enum : []
}

const phases = {
  idle: '방송 대기', prepared: '편성 완료', accepted: '방송 준비', playing: '방송 중',
  awaiting_listener: '재생 대기', completed: '방송 종료', stopped: '중지됨',
  failed: '재생 실패', interrupted: '중단됨', receipt_unavailable: '기록 확인 필요',
} as const

type Phase = keyof typeof phases
interface Cue { readonly kind: 'music' | 'speech' | 'panel' | 'answer'; readonly label: string }
export interface MediaView {
  readonly phase: Phase
  readonly label: string
  readonly active: boolean
  readonly request: string | null
  readonly title: string | null
  readonly current: Cue | null
  readonly next: Cue | null
  readonly position: number | null
  readonly progress: { readonly done: number; readonly total: number } | null
  readonly pending: 'skip' | 'stop' | 'interrupt' | null
  readonly passive: boolean
  readonly mail: ListenerPage | null | undefined
}

function invalid(): never {
  throw new Error('플레이어의 방송 상태를 확인할 수 없습니다.')
}

function nonempty(value: unknown): string {
  return typeof value === 'string' && value.trim() ? value : invalid()
}

function counter(value: unknown): number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : invalid()
}

function cue(value: unknown): Cue | null {
  if (value === undefined) return null
  if (!isRecord(value)) return invalid()
  const title = nonempty(value.title)
  switch (value.kind) {
    case 'music':
      if (typeof value.artist !== 'string') return invalid()
      return { kind: value.kind, label: value.artist ? title + ' · ' + value.artist : title }
    case 'speech': return { kind: value.kind, label: title + ' 멘트' }
    case 'panel': return { kind: value.kind, label: '패널 · ' + title }
    case 'answer': return { kind: value.kind, label: '청취자 답변' }
    default: return invalid()
  }
}

function decodeMediaView(raw: Record<string, unknown>, passive: boolean): MediaView {
  if (raw.protocol !== 'media_playbar_v1' || typeof raw.phase !== 'string'
    || !Object.hasOwn(phases, raw.phase) || typeof raw.active !== 'boolean') return invalid()
  const phase = raw.phase as Phase
  const live = phase === 'playing' || phase === 'accepted' || phase === 'awaiting_listener'
  if (phase !== 'receipt_unavailable' && raw.active !== live) return invalid()
  const pending = raw.pending_control ?? null
  if (pending !== null && pending !== 'skip' && pending !== 'stop' && pending !== 'interrupt') return invalid()
  const unknown = phase === 'receipt_unavailable'
  const idle = phase === 'idle'
  const request = idle || (unknown && !raw.active) ? null : nonempty(raw.request_id)
  const title = idle || unknown ? null : nonempty(raw.title)
  const position = raw.segment_index == null ? null : counter(raw.segment_index)
  const progress = idle || unknown ? null : {
    total: counter(raw.segments_total), done: counter(raw.played) + counter(raw.skipped),
  }
  const current = cue(raw.current)
  if (progress !== null && (progress.total === 0 || progress.done > progress.total
    || (position !== null && position >= progress.total))) return invalid()
  if ((phase === 'playing' || phase === 'awaiting_listener') && (position === null || !current)) return invalid()
  const mail = raw.mail_error ? undefined : listenerPage(raw.mail, request)
  return { phase, label: phases[phase], active: raw.active, request, title, current, next: cue(raw.next), position, progress, pending, passive, mail }
}

function listenerLink(value: unknown): string {
  if (typeof value !== 'string' || !/^http:\/\/127\.0\.0\.1:[1-9][0-9]{0,4}\/#[-a-zA-Z0-9_]{43}$/.test(value)
      || !URL.canParse(value)) {
    throw new Error('이 Mac의 개인 청취 링크를 확인하지 못했습니다.')
  }
  return value
}

export function bindMedia(
  instance: LaneAddonInstanceRow, epoch: number, signal: AbortSignal, onDenied: () => void,
) {
  if (!mediaCandidate(instance) || !sameOrigin() || !canAccessAdmin(authSession.peek())) return null
  const current = () => !signal.aborted && isEpochCurrent(epoch) && sameOrigin() && canAccessAdmin(authSession.peek())
  const address = { instance_id: instance.instance_id, expected_incarnation: instance.incarnation }
  const call = async (body: Record<string, unknown>) => {
    if (!current()) throw new Error('연결된 작업공간이 바뀌었습니다.')
    const response = await apiMutate<unknown>('POST', path, { ...address, ...body },
      { signal, cache: 'no-store', timeoutMs: DEFAULT_POST_TIMEOUT_MS })
    if (!current()) throw new Error('연결된 작업공간이 바뀌었습니다.')
    if (!response.ok) {
      // The operator can deny access before the workspace session refreshes.
      if (response.error.status === 401 || response.error.status === 403) onDenied()
      throw new Error('처리 결과를 확인하지 못했습니다. 새로고침으로 방송 상태를 확인해 주세요.')
    }
    return response.value
  }
  const invoke = async (tool: string, args: Record<string, unknown>) => {
    const reply = await call({ mode: 'invoke', arguments: { tool, arguments: args } })
    if (!isRecord(reply) || !isRecord(reply.result)) return invalid()
    if (reply.status === 'failed_before_effect' && reply.result.code === 'stale_segment') {
      throw new Error('이미 다음 순서입니다. 현재 곡을 확인해 주세요.')
    }
    if (reply.status !== 'confirmed') throw new Error('처리 결과를 확인하지 못했습니다. 방송 상태를 다시 확인해 주세요.')
    return { result: reply.result, readOnly: reply['io.github.jeong-sik/masc.observation-effect'] === 'reads_only' }
  }
  return {
    current,
    signal,
    async describe() {
      const description = await call({ mode: 'describe' })
      if (!isRecord(description)) return null
      const tools = playerTools(description)
      if (!['media_playbar', 'media_control', 'media_open'].every(name => tools.includes(name))) return null
      return { effects: description.operator_observation_effects === true, mail: tools.includes('media_message') }
    },
    async read() {
      const { result, readOnly } = await invoke('media_playbar', {})
      return decodeMediaView(result, readOnly)
    },
    async history(request: string, messageId: string) {
      const { result } = await invoke('media_playbar', { request_id: request, message_id: messageId })
      const page = listenerPage(result.mail, request)
      if (result.protocol !== 'media_playbar_v1' || result.request_id !== request
        || result.mail_error || page?.item.message_id !== messageId) return invalid()
      return page
    },
    async submit(request: string, message: ListenerMessage) {
      const { result } = await invoke('media_message', { request_id: request, message })
      const receipt = listenerReceipt(result, request)
      if (!receipt || receipt.message_id !== message.message_id
        || receipt.kind !== message.kind || receipt.text !== message.text) return invalid()
      return receipt
    },
    async link(request: string) {
      const { result } = await invoke('media_open', { request_id: request })
      if (result.request_id !== request) return invalid()
      return listenerLink(result.listener_url)
    },
    async control(request: string, command: 'stop' | 'skip', position: number | null) {
      if (command === 'skip' && position === null) return invalid()
      const control = command === 'stop' ? { command } : { command, segment_index: position }
      await invoke('media_control', { request_id: request, control })
    },
  }
}

export type MediaSession = NonNullable<ReturnType<typeof bindMedia>>
