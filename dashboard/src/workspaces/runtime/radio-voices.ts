/** Private Radio operator protocol. Public receiver and Keeper tools never participate. */
import { Schema } from '../../lib/wire-schema'
import { authSession, canManageWorkspaceContent, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { isRecord } from '../../lib/type-guards'
import { parseTimetable, type NewPerson, type ProgrammeEdit } from './radio-programmes'
import { parseStationSettings, type SettingChange } from './radio-station-settings'
import { isServingWorker, type LaneAddonInstanceRow } from './types'

const endpoint = '/api/v1/lane-addons/operator'
const name = Schema.NonEmptyString
const token = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/))
const route = Schema.Struct({ model: name, voice: Schema.optional(name) })
const profile = Schema.Struct({
  direction: Schema.optional(name), dialect: Schema.optional(name),
  models: Schema.optional(Schema.Array(route)), backchannel_models: Schema.optional(Schema.Array(route)),
})
const model = Schema.Struct({
  model: name, label: name, available: Schema.Boolean, may_charge: Schema.Boolean,
  voice_required: Schema.Boolean, speaker_mapping: Schema.Boolean,
  voices: Schema.Array(Schema.Struct({ id: name, label: name })),
})
const status = Schema.Struct({
  revision: token, language: name, default_model: Schema.NullOr(name),
  speakers: Schema.Array(Schema.Struct({ speaker: name, label: name, roles: Schema.Array(name), profile })),
  models: Schema.Array(model),
})

const engine = Schema.Literal('elevenlabs', 'flash', 'turbo', 'runtime', 'supertonic', 'system', 'local')
const timestamp = Schema.Finite.pipe(Schema.between(0, 8.64e12))
const failure = Schema.Struct({
  at: timestamp,
  reason: Schema.Literal('invalid_api_key', 'quota_exceeded', 'voice_not_found', 'http', 'websocket',
    'timeout', 'connection', 'invalid_audio', 'local_processing', 'unavailable'),
  http_status: Schema.NullOr(Schema.Int.pipe(Schema.between(100, 599))),
  ws_close_code: Schema.NullOr(Schema.Int.pipe(Schema.between(1000, 4999))),
})
const health = Schema.Struct({
  elevenlabs_key: Schema.Literal('missing', 'untested', 'accepted', 'rejected', 'unconfirmed'),
  latest_render: Schema.NullOr(Schema.Struct({ at: timestamp, requested: engine, used: engine, fallback: Schema.Boolean })),
  engines: Schema.Array(Schema.Struct({ engine, last_success_at: Schema.NullOr(timestamp), failure: Schema.NullOr(failure) })),
})
export type RadioVoiceHealth = Schema.Schema.Type<typeof health>

function parseHealth(raw: unknown): RadioVoiceHealth {
  const result = Schema.decodeUnknownResult(health, { onExcessProperty: 'error' })(raw)
  if (result.ok) {
    const { engines, latest_render: latest } = result.value
    const distinct = new Set(engines.map(item => item.engine)).size === engines.length
    const valid = latest
      ? (latest.fallback || latest.requested === latest.used)
        && engines.some(item => item.engine === latest.used && item.last_success_at === latest.at)
      : engines.every(item => item.last_success_at === null)
    if (distinct && valid) return result.value
  }
  throw new Error('음성 합성 상태의 형식을 확인할 수 없습니다.')
}

export type RadioVoiceRoute = Schema.Schema.Type<typeof route>
export type RadioVoiceProfile = Schema.Schema.Type<typeof profile>
export type RadioVoiceModel = Schema.Schema.Type<typeof model>
export type RadioVoices = Schema.Schema.Type<typeof status>
export type VoiceSection = 'models' | 'backchannel_models'

export function radioVoiceCandidate(instance: LaneAddonInstanceRow) {
  // The installer uses the operator's installation name as the package ID.
  const tools = instance.package?.exported_tools ?? []
  return instance.package?.ui_category === 'voice_media'
    && tools.includes('radio_status') && tools.includes('radio_speak')
    && (!instance.package.id || instance.package.id === instance.addon_id)
    && isServingWorker(instance)
}

function sameOrigin() {
  try {
    return new URL(resolveWorkspaceUrl(endpoint), location.href).origin === location.origin
  } catch {
    return false
  }
}

function parseCatalog(value: unknown): RadioVoices {
  const parsed = Schema.decodeUnknownResult(status, { onExcessProperty: 'error' })(value)
  if (!parsed.ok) throw new Error('Radio의 목소리 설정 형식을 확인할 수 없습니다. Add-on 버전을 확인해 주세요.')
  const result = parsed.value
  const keys = new Set(result.models.map(item => item.model))
  if (!keys.size || keys.size !== result.models.length
      || new Set(result.speakers.map(item => item.speaker)).size !== result.speakers.length
      || result.speakers.some(({profile: entry}) =>
        [...entry.models ?? [], ...entry.backchannel_models ?? []].some(r => !keys.has(r.model)))) {
    throw new Error('화자와 모델 목록이 일치하지 않습니다. 설정을 다시 읽어 주세요.')
  }
  return result
}

export function needsChoice(model: RadioVoiceModel, speaker: string) {
  return model.voice_required || (model.speaker_mapping && !model.voices.some(item => item.id === speaker))
}

export function initialRoute(model: RadioVoiceModel, speaker: string): RadioVoiceRoute {
  const first = needsChoice(model, speaker) && !model.speaker_mapping ? model.voices[0]?.id : undefined
  return first ? { model: model.model, voice: first } : { model: model.model }
}

export function canUse(route: RadioVoiceRoute, model: RadioVoiceModel, speaker: string) {
  return route.voice ? model.voices.some(item => item.id === route.voice) : !needsChoice(model, speaker)
}

function previewAudio(value: unknown): Blob {
  if (!isRecord(value) || value.state !== 'ready' || typeof value.audio_base64 !== 'string'
      || !value.audio_base64 || value.audio_base64.length > 524288) {
    throw new Error('음성을 만들지 못했습니다. 모델 실행 상태와 목소리 설정을 확인하거나 대사를 줄여 주세요.')
  }
  const binary = atob(value.audio_base64)
  const bytes = Uint8Array.from(binary, c => c.charCodeAt(0))
  return new Blob([bytes], { type: 'audio/mpeg' })
}

function waitForPoll(signal: AbortSignal, ms: number) {
  return new Promise<void>((resolve) => {
    const finish = () => {
      clearTimeout(timer)
      signal.removeEventListener('abort', finish)
      resolve()
    }
    const timer = setTimeout(finish, ms)
    if (signal.aborted) finish()
    else signal.addEventListener('abort', finish, { once: true })
  })
}

export class RadioVoiceRetryable extends Error {}

type RadioOperatorTool = 'radio_voices' | 'radio_settings'

function unsupported(tool: RadioOperatorTool) {
  switch (tool) {
    case 'radio_voices': return '목소리 설정을 지원하는 Radio Add-on을 설치해 주세요.'
    case 'radio_settings': return '방송국 설정을 지원하는 Radio Add-on을 설치해 주세요.'
  }
}

export function bindRadioVoices(instance: LaneAddonInstanceRow, epoch: number, signal: AbortSignal,
                               denied: () => void, available: () => boolean) {
  const current = () => !signal.aborted && isEpochCurrent(epoch) && sameOrigin()
    && canManageWorkspaceContent(authSession.peek())
  if (!radioVoiceCandidate(instance) || !current()) return null
  const target = { instance_id: instance.instance_id, expected_incarnation: instance.incarnation }
  const invoke = async (args: Record<string, unknown>, tool: RadioOperatorTool = 'radio_voices') => {
    if (!current()) throw new Error('작업 공간이 바뀌었습니다.')
    if (!available()) throw new RadioVoiceRetryable('방송국 연결을 확인한 후 다시 시도해 주세요.')
    const response = await apiMutate<unknown>('POST', endpoint, {
      ...target, mode: 'invoke', arguments: { tool, arguments: args },
    }, { signal, cache: 'no-store', timeoutMs: DEFAULT_POST_TIMEOUT_MS })
    if (!current()) throw new Error('작업 공간이 바뀌었습니다.')
    if (!response.ok) {
      if (response.error.status === 401 || response.error.status === 403) denied()
      const Failure = response.error.retryable ? RadioVoiceRetryable : Error
      throw new Failure('응답을 확인하지 못했습니다. 다시 요청하기 전에 현재 상태를 확인해 주세요.')
    }
    const reply = response.value
    if (!isRecord(reply) || !isRecord(reply.result)) throw new Error('Radio Add-on의 응답을 확인해 주세요.')
    if (reply.status === 'failed_before_effect') {
      if (reply.result.code === 'controller_busy') throw new RadioVoiceRetryable('앞선 요청이 처리 중입니다.')
      if (reply.result.code === 'unknown_tool') throw new Error(unsupported(tool))
      throw new Error(typeof reply.result.message === 'string' ? reply.result.message : '설정을 확인해 주세요.')
    }
    if (reply.status !== 'confirmed') throw new RadioVoiceRetryable('처리 결과가 불확실합니다. 다시 시도하기 전에 설정을 다시 읽어 주세요.')
    return reply.result
  }
  async function ready(keep: () => boolean) {
    while (current() && keep() && !available()) await waitForPoll(signal, 1000)
    return current() && keep()
  }
  return {
    current, ready,
    health: async () => parseHealth(await invoke({ action: 'health' })),
    read: async () => parseCatalog(await invoke({ action: 'status' })),
    save: async (revision: string, speaker: string, profile: RadioVoiceProfile) =>
      parseCatalog(await invoke({ action: 'save', revision, speaker, profile })),
    settings: async () => parseStationSettings(await invoke({ action: 'status' }, 'radio_settings')),
    saveSettings: async (revision: string, values: readonly SettingChange[]) =>
      parseStationSettings(await invoke({ action: 'save', revision, values }, 'radio_settings')),
    programmes: async () => parseTimetable(await invoke({ action: 'programmes' }, 'radio_settings')),
    saveProgrammes: async (revision: string, programmes: readonly ProgrammeEdit[]) =>
      parseTimetable(await invoke({ action: 'save_programmes', revision, programmes }, 'radio_settings')),
    addPerson: async (revision: string, person: NewPerson) =>
      parseTimetable(await invoke({ action: 'add_person', revision, ...person }, 'radio_settings')),
    async start(revision: string, speaker: string, route: RadioVoiceRoute,
                text: string, backchannel: boolean, paid: boolean) {
      const result = await invoke({ action: 'preview', revision, speaker, route, text, backchannel, allow_paid: paid })
      const id = Schema.decodeUnknownResult(token)(result.preview_id)
      if (!id.ok || result.state !== 'pending') throw new Error('미리듣기 요청을 확인하지 못했습니다.')
      return id.value
    },
    async listen(id: string, keep: () => boolean) {
      for (let count = 0; await ready(keep); count++) {
        const result = await invoke({ action: 'preview_result', preview_id: id })
        if (result.state !== 'pending') return previewAudio(result)
        await waitForPoll(signal, Math.min(2500, 450 + 150 * count))
      }
      return null
    },
  }
}

export type RadioVoiceSession = NonNullable<ReturnType<typeof bindRadioVoices>>
