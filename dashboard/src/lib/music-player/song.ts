// A MIDI file as the audio thread plays it: messages at frames.
import { musicRules } from '../../../../tools/music-rules/music-rules.mjs'
import type { BackingPath } from './backing'
import type { Clock, Message, Meter, Smf, Tempo } from './smf'

/** The timeline advances by at most one source frame per output frame. */
export const FULL_SPEED = 100

export interface Practice {
  /** In percent. The sign of the change follows the target. */
  readonly target: number
  readonly step: number
  /** Complete passes before each change of speed. */
  readonly repetitions: number
}

/** Beat and count-in bar numbers start at one. */
export type Pulse = { readonly beat: number; readonly beats: number } & (
  | { readonly counting: false }
  | { readonly counting: true; readonly bar: number; readonly bars: number }
)

export interface PulseMark {
  readonly at: number
  readonly value: Pulse
}

/** Channel messages in the order of their frames. */
export interface Line {
  readonly time: Int32Array
  /** The port, the status and the two values of each message. */
  readonly messages: Uint8Array
  readonly end: number
  /** Visible beats have no MIDI channel and can sound or remain silent. */
  readonly pulses?: readonly PulseMark[]
}

/** A song and how it is played. All places are frames of the song at full speed. */
export interface Song {
  /** Its number, by which the audio thread says which song a place is in. */
  readonly id: number
  readonly line: Line
  /** What is heard before the song begins. */
  readonly countIn: Line
  readonly repeat: { readonly from: number; readonly upto: number; readonly between?: Line } | null
  /** In percent. */
  readonly speed: number
  readonly practice?: Practice
  readonly backing?: BackingPath
}

export interface TickRange {
  readonly startTick: number
  readonly endTick: number
}

/** How the listener wants a song. */
export interface Wish {
  readonly repeat: TickRange | null
  /** In percent of what the file says. */
  readonly speed: number
  readonly practice?: Practice
  /** Ignore tempo changes and play every quarter at this BPM. */
  readonly fixedBpm?: number
  readonly metronome: boolean
  /** Count before the song begins. */
  readonly countIn: boolean
  /** Count at the tempo of the next pass, independently of starting or resuming. */
  readonly countBetween?: boolean
  /** Percent of the normal click velocity, including the count-in. */
  readonly clickVolume?: number
  readonly countInBars?: number
  readonly visualMetronome?: boolean
}

export interface Instrument {
  readonly bank: number
  readonly program: number
}

export const MESSAGE = 4
const HALF_A_MILLION = 500_000
const MICROSECONDS = 1_000_000
const MIN_BPM = 10
const MAX_BPM = 300
const MAX_PERCENT = 300
const COMMON_TIME: Meter = { tick: 0, numerator: 4, denominator: 4 }

/** A stretch of the song in which ticks are equally long. */
interface Stretch {
  readonly tick: number
  /** Not rounded, so that what follows is not moved by it. */
  readonly frame: number
  readonly framesInTick: number
}

/** The last one of `list` that begins by `value`. The first one begins before all. */
function lastBy<T>(list: readonly T[], value: number, begins: (item: T) => number): T {
  let low = 0
  let high = list.length
  while (high - low > 1) {
    const middle = (low + high) >> 1
    if (begins(list[middle]!) <= value) low = middle
    else high = middle
  }
  return list[low]!
}

/** Where a tick is in the sound, and the way back. */
export class TempoMap {
  private readonly stretches: readonly Stretch[]

  constructor(clock: Clock, tempos: readonly Tempo[], rate: number) {
    const lengthOf = (quarter: number) =>
      clock.kind === 'second' ? rate / clock.ticks : (rate * quarter) / (clock.ticks * MICROSECONDS)
    const stretches: Stretch[] = [{ tick: 0, frame: 0, framesInTick: lengthOf(HALF_A_MILLION) }]
    for (const [index, { tick, quarter }] of tempos.entries()) {
      // Only the final tempo at a tick can change the slope. Repeated
      // values and tempo events on a seconds clock add no boundaries.
      if (tempos[index + 1]?.tick === tick) continue
      const before = stretches.at(-1)!
      const framesInTick = lengthOf(quarter)
      if (framesInTick === before.framesInTick) continue
      const next = { tick, frame: before.frame + (tick - before.tick) * before.framesInTick, framesInTick }
      if (tick === 0) stretches[0] = next
      else stretches.push(next)
    }
    this.stretches = stretches
  }

  /** Both maps start at frame zero, so equal slopes and boundaries identify the same clock. */
  sameClock(other: TempoMap): boolean {
    return this.stretches.length === other.stretches.length && this.stretches.every(({ tick, framesInTick }, i) => {
      const stretch = other.stretches[i]!
      return tick === stretch.tick && framesInTick === stretch.framesInTick
    })
  }

  frameAt(tick: number): number {
    const { tick: from, frame, framesInTick } = lastBy(this.stretches, tick, stretch => stretch.tick)
    return Math.round(frame + (tick - from) * framesInTick)
  }

  /** The tick that a frame belongs to. */
  tickAt(at: number): number {
    const { tick, frame, framesInTick } = lastBy(this.stretches, at, stretch => Math.round(stretch.frame))
    const guess = tick + Math.max(0, Math.round((at - frame) / framesInTick))
    return this.frameAt(guess) <= at || guess === 0 ? guess : guess - 1
  }

  lengthOfTick(tick: number): number {
    return lastBy(this.stretches, tick, stretch => stretch.tick).framesInTick
  }
}

/**
 * For faster playback, place the MIDI messages closer together on the frame
 * line. The synthesizer still runs at the device rate and the proved timeline
 * still advances by at most one frame. Fixed BPM replaces only this map.
 */
export function playbackTiming(smf: Smf, rate: number, wish: Wish) {
  const { fixedBpm, speed, practice } = wish
  if (fixedBpm !== undefined) {
    if (smf.clock.kind !== 'quarter') throw new Error('초 단위 MIDI에서는 BPM을 고정할 수 없습니다.')
    if (!Number.isInteger(fixedBpm) || fixedBpm < MIN_BPM || fixedBpm > MAX_BPM || speed !== FULL_SPEED || practice) {
      throw new Error('고정 BPM은 10~300의 정수로 입력하고 다른 속도 설정과 따로 쓰세요.')
    }
    const tempos = [{ tick: 0, quarter: 60 * MICROSECONDS / fixedBpm }]
    return { map: new TempoMap(smf.clock, tempos, rate), speed: FULL_SPEED }
  }
  if (!Number.isInteger(speed) || speed < 1 || speed > MAX_PERCENT || (practice && speed > FULL_SPEED)) {
    throw new Error('재생 빠르기는 1~300%, 단계별 연습은 1~100%의 정수로 입력하세요.')
  }
  const frameRate = speed > FULL_SPEED ? rate * FULL_SPEED / speed : rate
  return { map: new TempoMap(smf.clock, smf.tempos, frameRate), speed: Math.min(FULL_SPEED, speed) }
}

interface Event {
  readonly at: number
  readonly port: number
  readonly status: number
  readonly first: number
  readonly second: number
}

// SMF messages already follow tick order. Mapping ticks to frames preserves
// that order, including two different ticks rounded to the same frame.
function lineOf(clicks: readonly Event[], end: number, pulses?: readonly PulseMark[],
  score?: { messages: readonly Message[]; map: TempoMap }): Line {
  const size = clicks.length + (score?.messages.length ?? 0)
  const time = new Int32Array(size)
  const messages = new Uint8Array(MESSAGE * size)
  let index = 0, last = 0
  function put(frame: number, event: Omit<Message, 'tick'>) {
    const offset = MESSAGE * index
    time[index++] = frame
    last = frame
    messages[offset] = event.port
    messages[offset + 1] = event.status
    messages[offset + 2] = event.first
    messages[offset + 3] = event.second
  }
  let click = 0
  if (score) {
    let tick = -1, frame = 0
    for (const message of score.messages) {
      if (tick !== message.tick) {
        tick = message.tick
        frame = score.map.frameAt(tick)
        // As in the stable sort, the click comes before all notes at a tie.
        while (click < clicks.length && clicks[click]!.at <= frame) {
          const event = clicks[click++]!
          put(event.at, event)
        }
      }
      put(frame, message)
    }
  }
  for (; click < clicks.length; click++) {
    const event = clicks[click]!
    put(event.at, event)
  }
  // A note can end on the last tick, and that is heard as well.
  return { time, messages, end: Math.max(end, last + 1), ...(pulses && { pulses }) }
}

// ---- Clicks ----

const NOTE_OFF = 0x80
const NOTE_ON = 0x90

/** The channel for drums. */
const DRUMS = 9
/** General MIDI Level 2 has the click of a metronome on this key of a drum kit. */
const CLICK = 33
const LOUDEST = 127
const FULL_VOLUME = 100
const MAX_COUNT_IN_BARS = 4

type Clicks = Pick<Wish, 'metronome' | 'countIn'>
type LiveClicks = Clicks & Pick<Wish, 'clickVolume' | 'countInBars' | 'visualMetronome' | 'countBetween'>

function clickSettings(smf: Smf, { clickVolume = FULL_VOLUME, countInBars = 1, visualMetronome = false,
  metronome, countIn, countBetween = false }: LiveClicks) {
  if (!Number.isInteger(clickVolume) || clickVolume < 0 || clickVolume > FULL_VOLUME)
    throw new Error('클릭 음량은 0~100%의 정수로 입력하세요.')
  if (!Number.isInteger(countInBars) || countInBars < 1 || countInBars > MAX_COUNT_IN_BARS)
    throw new Error('준비 박은 1~4마디로 입력하세요.')
  if (typeof countBetween !== 'boolean') throw new Error('반복 준비 박 설정을 확인하세요.')
  if (typeof visualMetronome !== 'boolean') throw new Error('박 표시 설정을 확인하세요.')
  const musical = smf.clock.kind === 'quarter'
  const velocity = musical ? Math.round(LOUDEST * clickVolume / FULL_VOLUME) : 0
  const port = velocity && (metronome || countIn || countBetween) ? clickPort(smf.messages) : 0
  return { velocity, port, bars: countInBars, visual: musical && visualMetronome }
}
type ClickSettings = ReturnType<typeof clickSettings>

// Both the SMF port event and a Line carry a single byte. After the last
// port, use a gap in the file instead of wrapping onto somebody's drums.
function clickPort(messages: readonly Message[]): number {
  const ports = new Set<number>()
  for (const message of messages) ports.add(message.port)
  const last = 0xff
  const next = Math.max(0, ...ports) + 1
  if (next <= last) return next
  for (let port = 0; port <= last; port++) if (!ports.has(port)) return port
  throw new Error('메트로놈과 준비 박을 위한 빈 MIDI 포트가 없습니다.')
}

/** Clicks have a port of their own, so that they do not change what the song has set. */
function click({ port, velocity }: ClickSettings, at: number, length: number): Event[] {
  return [
    { at, port, status: NOTE_ON | DRUMS, first: CLICK, second: velocity },
    { at: at + Math.max(1, Math.floor(length / 2)), port, status: NOTE_OFF | DRUMS, first: CLICK, second: 0 },
  ]
}

/** Four quarters are a whole note. */
function beatOf(clock: Clock, meter: Meter): number | null {
  return clock.kind === 'quarter' ? (clock.ticks * 4) / meter.denominator : null
}

/** One on each beat of the song. A meter begins to count where it is set. */
function metronome(smf: Smf, map: TempoMap, sound: ClickSettings | null, pulses?: PulseMark[], firstTick?: number): Event[] {
  const meters = smf.meters[0]?.tick === 0 ? smf.meters : [COMMON_TIME, ...smf.meters]
  const stop = firstTick === undefined ? Infinity : map.frameAt(smf.end)
  return meters.flatMap((meter, index) => {
    const beat = beatOf(smf.clock, meter)
    if (beat === null) return []
    const until = meters[index + 1]?.tick ?? smf.end
    const clicks: Event[] = []
    // A printed excerpt still follows the meter's original phase.
    const first = firstTick === undefined ? 0 : Math.max(0, Math.ceil((firstTick - meter.tick) / beat))
    for (let count = first; meter.tick + count * beat < until; count++) {
      const tick = meter.tick + count * beat
      const at = map.frameAt(tick)
      if (at >= stop) break
      pulses?.push({ at, value: { counting: false, beat: 1 + count % meter.numerator, beats: meter.numerator } })
      if (!sound) continue
      // A pickup can end inside a beat. Release this click before the
      // next meter strikes the same key, including during live playback.
      const length = map.frameAt(Math.min(tick + beat, until)) - at
      if (firstTick !== undefined && length < 2 && tick + beat < until)
        throw new Error('선택한 빠르기에서는 클릭을 서로 구별할 수 없습니다.')
      if (firstTick !== undefined && length === 0) continue
      for (const event of click(sound, at, length)) if (event.at < stop) clicks.push(event)
    }
    return clicks
  })
}

/**
 * A count-in at the starting meter and tempo. For live playback
 * between two beats, shorten the last count to reach the seek point.
 */
function countIn(smf: Smf, map: TempoMap, settings: ClickSettings, tick: number, fullBar: boolean): Line {
  const meter = lastBy([COMMON_TIME, ...smf.meters], tick, item => item.tick)
  const beat = beatOf(smf.clock, meter)
  if (beat === null) return NO_COUNT_IN
  const length = beat * map.lengthOfTick(tick)
  const since = fullBar ? 0 : ((tick - meter.tick) % beat) / beat
  const total = settings.bars * meter.numerator
  const beats = since > 0 ? total - 1 + since : total
  const end = Math.round(beats * length)
  if (end === 0 && !fullBar) return NO_COUNT_IN
  const pulses: PulseMark[] | undefined = settings.visual ? [] : undefined
  const clicks = Array.from({ length: total }, (_, count) => {
    const at = Math.round(count * length)
    const until = Math.min(end, Math.round((count + 1) * length))
    if (fullBar && until - at < 2) throw new Error('준비 박을 오디오 프레임으로 나타낼 수 없습니다.')
    if (at < until) pulses?.push({ at, value: { counting: true,
      beat: 1 + count % meter.numerator, beats: meter.numerator,
      bar: 1 + Math.floor(count / meter.numerator), bars: settings.bars } })
    // The last beat can be partial. Both click events must precede the
    // song, so omit a click when there is no separate frame for release.
    return settings.velocity === 0 || until - at < 2 ? [] : click(settings, at, until - at)
  }).flat()
  return lineOf(clicks, end, pulses)
}

export const NO_COUNT_IN: Line = { time: new Int32Array(0), messages: new Uint8Array(0), end: 0 }

/** Place a count-in on its own clock while warming a selected excerpt. */
export function excerptClocks(song: Song) {
  return {
    music: { ...song, countIn: NO_COUNT_IN },
    clicks: { ...song, line: song.countIn, countIn: NO_COUNT_IN },
  }
}

function linesOf(smf: Smf, map: TempoMap, wish: LiveClicks, tick: number, excerpt: boolean,
  settings = clickSettings(smf, wish)) {
  const sound = wish.metronome && settings.velocity > 0 ? settings : null
  const pulses: PulseMark[] | undefined = settings.visual ? [] : undefined
  const clicks = sound || pulses ? metronome(smf, map, sound, pulses, excerpt ? tick : undefined) : []
  // A short beat can release after the next one has already started.
  clicks.sort((a, b) => a.at - b.at)
  return {
    line: lineOf(clicks, map.frameAt(smf.end), pulses, { messages: smf.messages, map }),
    countIn: wish.countIn ? countIn(smf, map, settings, tick, excerpt) : NO_COUNT_IN,
  }
}

/** Print one pass. Warm up the instruments from tick zero, but start
 * clicks only inside the range and count a complete bar at its tempo. */
export function songForRange(smf: Smf, map: TempoMap, { startTick, endTick }: TickRange, clicks: Clicks): Song {
  if ((clicks.metronome || clicks.countIn) && smf.clock.kind !== 'quarter')
    throw new Error('초 단위 MIDI에는 준비 박과 메트로놈을 넣을 수 없습니다.')
  const until = map.frameAt(endTick)
  const messages = smf.messages.filter(m => m.tick < endTick && map.frameAt(m.tick) < until)
  const meters = smf.meters.filter(m => m.tick < endTick)
  const part = { ...smf, messages, meters, end: endTick }
  const lines = linesOf(part, map, { metronome: clicks.metronome, countIn: clicks.countIn }, startTick, true)
  return { id: 1, speed: FULL_SPEED, repeat: null, ...lines }
}

/** `tick` is where the song begins, which matters to the bar that is counted before. */
export function songOf(id: number, smf: Smf, map: TempoMap, wish: Wish, tick: number): Song {
  const { practice, speed } = wish
  const percent = (n: number) => Number.isInteger(n) && n > 0 && n <= FULL_SPEED
  if (!percent(speed)) throw new Error('재생 빠르기는 1~100% 사이의 정수로 입력하세요.')
  if (practice) {
    if (!wish.repeat || wish.repeat.startTick >= wish.repeat.endTick) throw new Error('연습할 구간을 고르세요.')
    if (!percent(practice.target) || !percent(practice.step) || practice.target === speed
      || !Number.isSafeInteger(practice.repetitions) || practice.repetitions < 1) {
      throw new Error('연습 시작과 목표 빠르기, 변화 폭, 반복 횟수를 확인하세요.')
    }
  }
  const settings = clickSettings(smf, wish.repeat ? wish : { ...wish, countBetween: false })
  let repeat: Song['repeat'] = null
  if (wish.repeat) {
    const { startTick, endTick } = wish.repeat
    const from = map.frameAt(startTick)
    // A tick can be shorter than a frame.
    const upto = Math.max(from + 1, map.frameAt(endTick))
    const between = wish.countBetween && countIn(smf, map, settings, startTick, true)
    repeat = between && between.end ? { from, upto, between } : { from, upto }
  }
  return {
    id,
    ...linesOf(smf, map, wish, tick, false, settings),
    repeat,
    speed,
    ...(practice && { practice }),
  }
}

/** All instruments that a song asks for, each once. */
export function instrumentsOf({ line, repeat, countIn: before }: Song): Instrument[] {
  const uses = musicRules.uses()
  // A channel asks for the same instrument until something else is said to it, so of its notes in a row one is enough.
  const asked = new Set<number>()
  for (const { messages } of repeat?.between ? [before, line, repeat.between] : [before, line]) {
    for (let at = 0; at < messages.length; at += MESSAGE) {
      const port = messages[at]!, status = messages[at + 1]!, second = messages[at + 3]!
      const channel = port * 256 + (status & 15)
      if (status >> 4 === NOTE_ON >> 4) {
        if (second === 0 || asked.has(channel)) continue
        asked.add(channel)
      } else if (status >> 4 !== NOTE_OFF >> 4) asked.delete(channel)
      else continue
      uses.hear(port, status, messages[at + 2]!, second)
    }
  }
  return uses.list().map(([bank, program]) => ({ bank, program }))
}
