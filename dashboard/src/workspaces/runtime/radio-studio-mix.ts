import { encodeWav16, mixToMono } from '../../lib/voice-wav'
import { canUse, type RadioVoiceRoute, type RadioVoices, type RadioVoiceSession } from './radio-voices'
import type { StudioTurn } from './radio-studio'

type Stem = {
  actor: string
  speaker: string
  route: RadioVoiceRoute
  label: string
  text: string
  at: number | null
  paid: boolean
}
export type MixPlan = { stems: Stem[]; missing: string[] }

export function planMix(turns: readonly StudioTurn[], voices: RadioVoices, cast: ReadonlyMap<string, string>): MixPlan {
  const stems: Stem[] = []
  const missing = new Set<string>()
  for (const turn of turns) {
    if (turn.decision !== 'speak' || !turn.text) continue
    const speaker = cast.get(turn.actor) ?? turn.actor
    const profile = voices.speakers.find(item => item.speaker === speaker)?.profile
    if (!profile) { missing.add(turn.actor); continue }
    function add(text: string, at: number | null) {
      const plan = at !== null && profile?.backchannel_models?.length
        ? profile.backchannel_models : profile?.models ?? (voices.default_model ? [{ model: voices.default_model }] : [])
      for (const route of plan) {
        const voice = voices.models.find(item => item.model === route.model)
        if (!voice?.available || !canUse(route, voice, speaker)) continue
        const preset = voice.voices.find(item => item.id === ('voice' in route ? route.voice : undefined))?.label
        stems.push({ actor: turn.actor, speaker, route, label: [voice.label, preset].filter(Boolean).join(' · '),
          text, at, paid: voice.may_charge })
        return
      }
      missing.add(turn.actor)
    }
    if (turn.backchannel) add(turn.backchannel.text, turn.backchannel.at_ms)
    add(turn.text, null)
  }
  return { stems, missing: [...missing] }
}

const MIX_RATE = 44_100

/** Only the speaker can request an overlap. An invalid position never moves their words. */
export async function renderMix(session: RadioVoiceSession, revision: string, stems: readonly Stem[],
                                allowPaid: boolean, current: () => boolean, update: (message: string) => void) {
  if (!allowPaid && stems.some(s => s.paid)) throw new Error('유료 음성 사용을 먼저 확인해 주세요.')
  if (typeof OfflineAudioContext === 'undefined') throw new Error('이 브라우저에서는 오디오를 합칠 수 없습니다.')
  const decoder = new OfflineAudioContext(1, 1, MIX_RATE)
  let length = 0
  let previous = 0
  const omitted: string[] = []
  const tracks: Array<{ offset: number; samples: Float32Array }> = []
  for (const [index, stem] of stems.entries()) {
    if (!current()) return null
    const cue = stem.at !== null
    const offset = stem.at === null ? length : previous + Math.round(MIX_RATE * stem.at / 1000)
    if (cue && offset >= length) { omitted.push(stem.actor); continue }
    update(`${index + 1} / ${stems.length} · ${stem.actor} · ${stem.label}`)
    const id = await session.start(revision, stem.speaker, stem.route, stem.text, cue, stem.paid && allowPaid)
    if (!current()) return null
    const audio = await session.listen(id, current)
    if (!audio || !current()) return null
    const decoded = await decoder.decodeAudioData(await audio.arrayBuffer())
    if (cue && offset + decoded.length > length) { omitted.push(stem.actor); continue }
    if (!cue) {
      previous = length
      length += decoded.length
      // A mono PCM16 RIFF file stores 36 + 2 * frames in one unsigned 32-bit field.
      if (36 + 2 * length > 0xffff_ffff) throw new Error('WAV 한 파일에 담을 수 있는 길이를 넘었습니다.')
    }
    const samples = mixToMono(Array.from({ length: decoded.numberOfChannels }, (_, i) => decoded.getChannelData(i)))
    tracks.push({ samples, offset })
  }
  if (!current()) return null
  if (!length) throw new Error('소리로 만들 발언이 없습니다.')
  const mixed = new Float32Array(length)
  let peak = 1
  for (const { offset, samples } of tracks) {
    for (const [i, sample] of samples.entries()) {
      const value = (mixed[offset + i] ?? 0) + sample
      mixed[offset + i] = value
      peak = Math.max(peak, Math.abs(value))
    }
  }
  if (peak > 1) for (let i = 0; i < length; i++) mixed[i] = mixed[i]! / peak
  return { audio: new Blob([encodeWav16(mixed, MIX_RATE)], { type: 'audio/wav' }), omitted }
}
