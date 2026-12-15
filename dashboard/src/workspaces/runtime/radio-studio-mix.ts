import { encodeWav16, mixToMono } from '../../lib/voice-wav'
import { canUse, RadioVoiceRetryable, type RadioVoiceRoute, type RadioVoices, type RadioVoiceSession } from './radio-voices'
import type { StudioTurn } from './radio-studio'

type Stem = {
  turn: number
  actor: string
  speaker: string
  route: RadioVoiceRoute
  label: string
  text: string
  at: number | null
  paid: boolean
}
export type MixPlan = { stems: Stem[]; missing: string[] }

// An overlap belongs both to its speaker's response and to the original
// preceding line. Removing either must not move the reaction to a new host.
export function selectedSpeech(turns: readonly StudioTurn[], excluded: ReadonlySet<number>) {
  const selected: StudioTurn[] = []
  for (const [index, turn] of turns.entries()) {
    if (turn.decision !== 'speak' || excluded.has(turn.id)) continue
    const before = turns[index - 1]
    const keepCue = before?.decision === 'speak' && !excluded.has(before.id)
    selected.push(turn.backchannel && !keepCue ? { ...turn, backchannel: null } : turn)
  }
  return selected
}

export function planMix(turns: readonly StudioTurn[], voices: RadioVoices,
                        cast: ReadonlyMap<string, string>, includeCues = true): MixPlan {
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
        stems.push({ turn: turn.id, actor: turn.actor, speaker, route, label: [voice.label, preset].filter(Boolean).join(' · '),
          text, at, paid: voice.may_charge })
        return
      }
      missing.add(turn.actor)
    }
    if (includeCues && turn.backchannel) add(turn.backchannel.text, turn.backchannel.at_ms)
    add(turn.text, null)
  }
  return { stems, missing: [...missing] }
}

const MIX_RATE = 44_100

type Track = { stem: Stem; offset: number; samples: Float32Array }
type Span = { start: number; end: number }
export type Tape = { length: number; tracks: Track[]; omitted: string[]; pauses: Span[]; longestPauseMs: number }

// Measure before gain or mute changes. Only exact zero padding at a join
// is removable. A cue and the line it overlaps occupy one time span.
function measurePauses(tracks: readonly Track[]) {
  const spans: Span[] = []
  for (const { stem, offset, samples } of tracks) {
    const first = samples.findIndex(sample => sample !== 0)
    if (first === -1) {
      // Keep a silent line's full duration. Silent overlays add no sound.
      if (stem.at === null) spans.push({ start: offset, end: offset + samples.length })
      continue
    }
    let end = samples.length
    while (samples[end - 1] === 0) end--
    const prior = spans.at(-1)
    if (stem.at !== null && prior) {
      prior.start = Math.min(prior.start, offset + first)
      prior.end = Math.max(prior.end, offset + end)
    } else spans.push({ start: offset + first, end: offset + end })
  }
  const pauses: Span[] = []
  let longest = 0
  for (let i = 1; i < spans.length; i++) {
    const start = spans[i - 1]!.end
    const end = spans[i]!.start
    if (end <= start) continue
    pauses.push({ start, end })
    longest = Math.max(longest, end - start)
  }
  return { pauses, longestPauseMs: Math.ceil(longest * 1000 / MIX_RATE) }
}

// Compact the new mix in one pass. The decoded tracks and cue offsets are
// kept intact so moving the control back restores the original timing.
function limitPauses(mixed: Float32Array, pauses: readonly Span[], limitMs: number) {
  const keep = Math.round(limitMs * MIX_RATE / 1000)
  let read = 0
  let write = 0
  for (const { start, end } of pauses) {
    if (end - start <= keep) continue
    mixed.copyWithin(write, read, start + keep)
    write += start + keep - read
    read = end
  }
  mixed.copyWithin(write, read)
  return mixed.subarray(0, write + mixed.length - read)
}

interface RenderOptions {
  session: RadioVoiceSession
  voiceRevision: string
  revision: string
  stems: readonly Stem[]
  allowPaid: boolean
  current: () => boolean
  update: (message: string) => void
  retry: (message: string) => Promise<boolean>
}

/** Only the speaker can request an overlap. An invalid position never moves their words. */
export async function renderMix(options: RenderOptions): Promise<Tape | null> {
  const { session, voiceRevision, revision, stems, allowPaid, current, update, retry } = options
  if (!allowPaid && stems.some(s => s.paid)) throw new Error('유료 음성 사용을 먼저 확인해 주세요.')
  if (typeof OfflineAudioContext === 'undefined') throw new Error('이 브라우저에서는 오디오를 합칠 수 없습니다.')
  const decoder = new OfflineAudioContext(1, 1, MIX_RATE)
  let length = 0
  let previous = 0
  const omitted: string[] = []
  const tracks: Track[] = []
  for (const [index, stem] of stems.entries()) {
    if (!current()) return null
    const cue = stem.at !== null
    const offset = stem.at === null ? length : previous + Math.round(MIX_RATE * stem.at / 1000)
    if (cue && offset >= length) { omitted.push(stem.actor); continue }
    update(`${index + 1} / ${stems.length} · ${stem.actor} · ${stem.label}`)
    if (!await session.ready(current)) return null
    const id = await session.start(voiceRevision, stem.speaker, stem.route, { revision, turn_id: stem.turn },
      cue, stem.paid && allowPaid)
    // Only a confirmed preview ID can be retried. Earlier clips stay in this job.
    let audio: Blob | null = null
    while (current()) {
      try {
        audio = await session.listen(id, current)
        break
      } catch (error) {
        if (!current()) return null
        if (!(error instanceof RadioVoiceRetryable)) throw error
        if (!await retry(error.message)) return null
      }
    }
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
    tracks.push({ stem, samples, offset })
  }
  if (!current()) return null
  if (!length) throw new Error('소리로 만들 발언이 없습니다.')
  return { length, tracks, omitted, ...measurePauses(tracks) }
}

// Always start from the original recording. Closing a gap shifts surviving
// tracks together and keeps each reaction at its offset in the same line.
export function selectRecording(tape: Tape, excluded: ReadonlySet<number>): Tape {
  if (!excluded.size) return tape
  const tracks: Track[] = []
  let removed = 0
  let priorExcluded = false
  for (const track of tape.tracks) {
    const skip = excluded.has(track.stem.turn)
    if (track.stem.at === null) {
      priorExcluded = skip
      if (skip) {
        removed += track.samples.length
        continue
      }
    } else if (skip || priorExcluded) continue
    tracks.push({ ...track, offset: track.offset - removed })
  }
  return { length: tape.length - removed, tracks, omitted: tape.omitted, ...measurePauses(tracks) }
}

// Adjust only the locally decoded tracks. No further speech requests or edits to the take.
export function mixdown(tape: Tape, levels: ReadonlyMap<string, number>, muted: ReadonlySet<number>,
                        pauseMs = tape.longestPauseMs) {
  const { length, tracks, pauses, longestPauseMs } = tape
  if (!Number.isSafeInteger(pauseMs) || pauseMs < 0) throw new Error('발언 사이 무음 길이를 확인하세요.')
  const mixed = new Float32Array(length)
  let peak = 1
  for (const { stem, offset, samples } of tracks) {
    if (stem.at !== null && muted.has(stem.turn)) continue
    const gain = levels.get(stem.actor) ?? 1
    for (let i = 0; i < samples.length; i++) {
      const value = (mixed[offset + i] ?? 0) + samples[i]! * gain
      mixed[offset + i] = value
      peak = Math.max(peak, Math.abs(value))
    }
  }
  if (peak > 1) for (let i = 0; i < length; i++) mixed[i] = mixed[i]! / peak
  const frames = pauseMs < longestPauseMs ? limitPauses(mixed, pauses, pauseMs) : mixed
  return new Blob([encodeWav16(frames, MIX_RATE)], { type: 'audio/wav' })
}
