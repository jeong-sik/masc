// The part of the player that runs where the sound is made. The proved rules say what sounds
// next, and the arithmetic makes it. Nothing here waits, and no turn does more than a little of
// what has to be prepared: a turn that takes longer than its sound lasts is heard as a gap.
import {
  musicRules,
  type Font,
  type Moment,
  type Player,
  type Refused,
  type Timeline,
} from '../../../../tools/music-rules/music-rules.mjs'
import type { Arithmetic } from './arithmetic'
import { MasterBus, type Mastering } from './mastering'
import { OUTPUT_GAIN } from './protocol'
import { backingTime, mixBacking, type BackingAudio } from './backing'
import { PulseCursor, type ReportPulse } from './pulse'
import { FULL_SPEED, MESSAGE, NO_COUNT_IN, type Line, type Practice, type Song } from './song'
import { betweenPasses, messagesBehind, planOf, SONG, type PlaybackPlan } from './playback-plan'

export type Order =
  | { readonly kind: 'font'; readonly id: string; readonly bytes: Uint8Array }
  | { readonly kind: 'instrument'; readonly font: string; readonly bank: number; readonly program: number }
  | { readonly kind: 'backing'; readonly audio: BackingAudio | null }
  | { readonly kind: 'backingGain'; readonly gain: number }
  | { readonly kind: 'mastering'; readonly settings: Mastering | null }
  /** Plays the song from a frame on. */
  | { readonly kind: 'play'; readonly song: Song; readonly from: number }
  /** Goes on with this song in the place of the one that plays. */
  | { readonly kind: 'change'; readonly song: Song }
  | { readonly kind: 'stop' }

/** The opening count has no frame. During a repeat count, show the next start. */
export interface Where {
  readonly song: number
  readonly frame: number | null
  readonly practice?: Progress
  readonly backing?: { readonly id: number; readonly seconds: number }
}

export interface Progress {
  readonly speed: number
  /** Zero while playing the rest of a pass after a seek into the middle. */
  readonly pass: number
}

interface Training {
  readonly plan: Practice
  readonly asked: PlaybackPlan
  progress: Progress
}

type Loading = Extract<Order, { kind: 'font' | 'instrument' }>
type Playing = Extract<Order, { kind: 'play' | 'change' }> & { readonly restartPulse?: boolean }

/** The rules look at the stages of all notes once in so many frames. */
const BLOCK = 64
const SAMPLE = 2
/** One step of what is prepared: 0.3 to 0.7 ms of work on an M3. */
const STEP = { messages: 64, recordings: 8, samples: 1 << 16 } as const
/** While nothing plays, nothing can be interrupted. */
const STEPS_IN_SILENCE = 8

/** What the messages before a place have set. */
interface Before {
  readonly count: number
  readonly moment: Moment
}

interface Now {
  readonly timeline: Timeline
  readonly plan: PlaybackPlan
  readonly song: Song
  /** What holds where the repeated part begins. */
  readonly again: Before | null
  readonly training: Training | null
}

function accepted<T extends object>(answer: T | Refused): T {
  if ('refused' in answer) throw new Error(answer.refused)
  return answer
}

/** How many messages two songs begin with alike, each at its frame. */
function alike(a: Line, b: Line): number {
  const most = Math.min(a.time.length, b.time.length)
  let count = 0
  const same = (at: number) => a.messages[at] === b.messages[at]
  while (count < most && a.time[count] === b.time[count]
    && same(MESSAGE * count) && same(MESSAGE * count + 1) && same(MESSAGE * count + 2) && same(MESSAGE * count + 3)) count += 1
  return count
}

function trainingFor(song: Song, asked: PlaybackPlan, from: number, previous?: Now): Training | null {
  if (!song.practice) return null
  const plan = song.practice
  const old = previous?.training
  if (old && old.asked.from === asked.from && old.asked.finish === asked.finish && old.asked.speed === asked.speed
    && old.plan.step === plan.step && old.plan.repetitions === plan.repetitions && old.plan.target === plan.target) {
    return { plan, asked, progress: old.progress }
  }
  const partial = from > asked.from && from < asked.finish
  return { plan, asked, progress: { speed: song.speed, pass: partial ? 0 : 1 } }
}

function completePass(timeline: Timeline, training: Training): void {
  const { plan, progress, asked } = training
  if (progress.pass < plan.repetitions) {
    training.progress = { ...progress, pass: progress.pass + 1 }
    return
  }
  const speed = progress.speed < plan.target
    ? Math.min(plan.target, progress.speed + plan.step)
    : Math.max(plan.target, progress.speed - plan.step)
  // Change speed at the first frame after the music, preserving the pending click or note.
  accepted(timeline.change({ ...asked, speed })).follow()
  training.progress = { speed, pass: 1 }
}

export class PlayerCore {
  private readonly rules: Player
  private readonly fonts = new Map<string, { readonly font: Font; readonly sound: number }>()
  private readonly loading: Loading[] = []
  private loads: Generator<void, void> | null = null
  /** The last song that was asked for, and the work on one before it. */
  private next: Playing | null = null
  private turns: { readonly order: Playing; readonly work: Generator<void, void> } | null = null
  private now: Now | null = null
  private backing: BackingAudio | null = null
  private master: MasterBus | null = null
  private readonly pulses: PulseCursor | null

  constructor(private readonly arithmetic: Arithmetic, private readonly rate: number, reportPulse?: ReportPulse) {
    this.rules = accepted(musicRules.player(rate))
    this.pulses = reportPulse ? new PulseCursor(reportPulse) : null
  }

  get ringing(): boolean {
    return this.master?.ringing ?? false
  }

  get playing(): boolean {
    return this.now !== null
  }

  /** Something is prepared that is not heard yet. */
  get busy(): boolean {
    return this.loads !== null || this.loading.length > 0 || this.next !== null || this.turns !== null
  }

  where(): Where | null {
    if (this.now === null) return null
    const { song, timeline, plan, training } = this.now
    const place = timeline.place()
    if (place.length === 0) return null
    const [line, whole, part] = place
    const audio = this.backing
    const counting = betweenPasses(plan, place)
    const backing = line === SONG && !counting && audio && song.backing?.id === audio.id
      ? { id: audio.id, seconds: backingTime(song.backing, audio.clip, whole + part / FULL_SPEED) } : undefined
    return { song: song.id, frame: line !== SONG ? null : counting ? plan.from : whole,
      ...(backing && { backing }),
      ...(training && { practice: training.progress }) }
  }

  tell(order: Order): void {
    switch (order.kind) {
      case 'mastering':
        if (order.settings?.enabled) this.master ??= new MasterBus(this.rate, 1 / OUTPUT_GAIN)
        this.master?.configure(order.settings)
        return
      case 'backing':
        this.backing = order.audio
        return
      case 'backingGain':
        if (this.backing) this.backing = { ...this.backing, gain: order.gain }
        return
      case 'font':
      case 'instrument':
        this.loading.push(order)
        return
      case 'play':
        // A seek replaces the running timeline. Silence it before budgeting
        // preparation work so the next block cannot replay its old position.
        this.now = null
        this.pulses?.reset()
        this.master?.reset()
        this.arithmetic.follow(this.rules.stop())
        this.turns = null
        this.next = order
        return
      case 'change': {
        // A song that was to play and is changed before anyone heard it plays as the changed one.
        const waiting = this.next ?? this.turns?.order
        if (waiting?.kind === 'play') {
          this.turns = null
          this.next = { ...waiting, song: order.song }
        } else if (order.song.line.pulses && this.next && (!this.next.song.line.pulses || this.next.restartPulse)) {
          // The page already cleared its indicator. Carry that boundary
          // through superseded changes until this song actually takes over.
          this.next = { ...order, restartPulse: true }
        } else this.next = order
        return
      }
      case 'stop':
        this.master?.reset()
        this.pulses?.reset()
        this.turns = null
        this.next = null
        if (this.now === null) return
        this.now = null
        this.arithmetic.follow(this.rules.stop())
        return
      default:
        return order satisfies never
    }
  }

  /**
   * Makes the next frames, and names the song that came to its end in them. `alone` says that no
   * other player makes music in the same thread.
   */
  render(left: Float32Array, right: Float32Array, alone: boolean): number | null {
    this.prepare(alone && this.now === null ? STEPS_IN_SILENCE : 1)
    const { now } = this
    const frames = left.length
    let done = 0
    let mastered = 0
    if (now !== null) {
      const { timeline, training, plan } = now
      const audio = this.backing
      const pulses = now.song.line.pulses ? this.pulses : null
      const path = audio && audio.gain > 0 && now.song.backing?.id === audio.id ? now.song.backing : null
      const songEnd = plan.finish
      let start = 0
      while (start < frames) {
        let length = frames - start
        let completed = false
        let position: number | null = null
        const speed = training?.progress.speed ?? now.song.speed
        const advancing = training && speed !== training.plan.target
        if (advancing || path || pulses || plan.between) {
          const place = timeline.place()
          if (place.length === 0) break
          const [lane, whole, part] = place
          const between = betweenPasses(plan, place)
          const end = lane !== SONG ? now.song.countIn.end : between ? plan.upto : songEnd
          const until = Math.ceil(((end - whole) * FULL_SPEED - part) / speed)
          length = Math.min(length, until)
          if (pulses) {
            const line = lane !== SONG ? now.song.countIn : between && plan.between ? plan.between : now.song.line
            pulses.read(now.song.id, line, between ? whole - songEnd : whole, part, speed, start, length)
            if (length === until) pulses.reset()
          }
          if (lane === SONG && !between) {
            position = whole + part / FULL_SPEED
            completed = length === until
          }
        }
        for (const [offset, line, first, last] of timeline.play(length)) {
          this.sound(left, right, done, start + offset)
          done = start + offset
          this.hear(now, line, first, last)
        }
        if (audio && path && position !== null) {
          this.sound(left, right, done, start + length)
          done = start + length
          mixBacking(audio, path, left, right, start, length, position, speed, songEnd)
        }
        start += length
        if (completed && plan.between) {
          // Finish this piece before silencing held notes and the reverb.
          // The first click may fall in the very same output block.
          this.sound(left, right, done, start)
          done = start
          if (this.master) {
            this.master.process(left.subarray(mastered, start), right.subarray(mastered, start))
            this.master.reset()
            mastered = start
          }
          this.arithmetic.follow(this.rules.stop())
        }
        if (completed && training && advancing) completePass(timeline, training)
      }
    }
    this.sound(left, right, done, frames)
    if (mastered) this.master?.process(left.subarray(mastered), right.subarray(mastered))
    else this.master?.process(left, right)
    if (now === null || now.timeline.place().length > 0) return null
    this.now = null
    this.arithmetic.follow(this.rules.release())
    return now.song.id
  }

  private sound(left: Float32Array, right: Float32Array, from: number, until: number): void {
    for (let at = from; at < until;) {
      const frames = Math.min(BLOCK, until - at)
      this.arithmetic.render(left, right, at, frames)
      this.arithmetic.follow(this.rules.pass(frames))
      at += frames
    }
  }

  private hear({ song, again, plan }: Now, line: number, first: number, last: number): void {
    // The block is split at the end of the music. No piece straddles the count.
    const clicks = line === SONG && first >= plan.firstClick ? plan.between : undefined
    const { messages } = line !== SONG ? song.countIn : clicks ?? song.line
    const mark = line === SONG ? plan.marker : Infinity
    for (let event = first; event < last; event++) {
      if (event === mark) {
        if (again !== null) this.arithmetic.follow(again.moment.takeUp(true))
        continue
      }
      const index = clicks ? event - plan.firstClick : event > mark ? event - 1 : event
      const at = MESSAGE * index
      this.arithmetic.follow(this.rules.hear(messages[at]!, messages[at + 1]!, messages[at + 2]!, messages[at + 3]!))
    }
  }

  // ---- What is prepared while the music plays ----

  private prepare(most: number): void {
    for (let step = 0; step < most; step++) if (!this.step()) return
  }

  /** Does one step, unless nothing is left to do. */
  private step(): boolean {
    if (this.turns !== null) {
      if (this.turns.work.next().done) this.turns = null
      return true
    }
    if (this.loads !== null) {
      if (this.loads.next().done) this.loads = null
      return true
    }
    // A song is sent after the instruments that it needs.
    const load = this.loading.shift()
    if (load !== undefined) {
      this.loads = load.kind === 'font' ? this.takeFont(load.id, load.bytes) : this.takeInstrument(load)
      return true
    }
    const order = this.next
    if (order === null) return false
    this.next = null
    this.turns = { order, work: order.kind === 'play' ? this.begin(order.song, order.from)
      : this.goOnWith(order.song, order.restartPulse) }
    return true
  }

  private *takeFont(id: string, bytes: Uint8Array): Generator<void, void> {
    const font = accepted(this.rules.read(bytes))
    yield
    const room = this.arithmetic.room(font.soundSize)
    const samples = bytes.subarray(font.soundAt, font.soundAt + SAMPLE * font.soundSize)
    for (let from = 0; from < font.soundSize; from += STEP.samples) {
      room.fill(samples.subarray(SAMPLE * from, SAMPLE * (from + STEP.samples)))
      yield
    }
    this.fonts.set(id, { font, sound: room.finish() })
  }

  private *takeInstrument({ font: id, bank, program }: Extract<Loading, { kind: 'instrument' }>): Generator<void, void> {
    const held = this.fonts.get(id)
    if (held === undefined) throw new Error(`the font ${id} is not there`)
    for (const [index, teach] of held.font.prepare(held.sound, bank, program).entries()) {
      this.arithmetic.follow(teach())
      if (index % STEP.recordings === STEP.recordings - 1) yield
    }
  }

  /** Hears messages without a sound. */
  private *hearSilently(moment: Moment, { messages }: Line, from: number, until: number): Generator<void, void> {
    for (let index = from; index < until; index++) {
      const at = MESSAGE * index
      moment.hear(messages[at]!, messages[at + 1]!, messages[at + 2]!, messages[at + 3]!)
      if ((index - from) % STEP.messages === STEP.messages - 1) yield
    }
  }

  /** What holds where the repeated part begins. `known` is it already, if as many messages come before. */
  private *beforeRepeat(line: Line, plan: PlaybackPlan, known: Before | null): Generator<void, Before | null> {
    if (!plan.repeats) return null
    const count = plan.marker
    if (known?.count === count) return known
    const moment = this.rules.moment()
    yield* this.hearSilently(moment, line, 0, count)
    return { count, moment }
  }

  private *begin(song: Song, from: number): Generator<void, void> {
    const asked = planOf(song)
    // Positions after the section end belong to the score, never to its virtual count.
    const start = asked.between && from >= asked.finish ? asked.from : from
    const timeline = accepted(musicRules.start(asked, start))
    const again = yield* this.beforeRepeat(song.line, asked, null)
    const behind = messagesBehind(asked, timeline.place()) ?? 0
    const near = again !== null && again.count <= behind ? again : { count: 0, moment: this.rules.moment() }
    const moment = near.moment.copy()
    yield* this.hearSilently(moment, song.line, near.count, behind)
    this.arithmetic.follow(moment.takeUp(false))
    this.now = { timeline, plan: asked, song, again, training: trainingFor(song, asked, start) }
  }

  /** The song that plays is heard until this one is ready, so the place moves on meanwhile. */
  private *goOnWith(song: Song, restartPulse = false): Generator<void, void> {
    const playing = this.now
    // It ended before the page knew.
    if (playing === null) return
    const same = alike(playing.song.line, song.line)
    const known = playing.again !== null && playing.again.count <= same ? playing.again : null
    const asked = planOf(song)
    const again = yield* this.beforeRepeat(song.line, asked, known)
    const preparedSpeed = song.practice && playing.training ? playing.training.progress.speed : song.speed
    const change = accepted(playing.timeline.change({ ...asked, speed: preparedSpeed }))
    let ready: Before | null = null
    for (;;) {
      if (this.now === null) return
      const previous = playing.timeline.place()
      const next = change.place()
      const inCount = betweenPasses(playing.plan, previous)
      if ((inCount || betweenPasses(asked, next))
          && (playing.plan.from !== asked.from || playing.plan.finish !== asked.finish || !playing.plan.repeats || !asked.repeats)) {
        // A different range has no common position inside the count.
        this.pulses?.reset()
        this.master?.reset()
        this.arithmetic.follow(this.rules.stop())
        this.now = null
        yield* this.begin({ ...song, countIn: NO_COUNT_IN }, asked.repeats ? asked.from : playing.plan.from)
        return
      }
      const heard = messagesBehind(playing.plan, previous)
      const behind = messagesBehind(asked, next)
      // What was heard is all that comes before this place, so nothing has to be made up for.
      if (behind === null || (behind === heard && behind <= same)) break
      if (ready === null || ready.count > behind) {
        ready = again !== null && again.count <= behind
          ? { count: again.count, moment: again.moment.copy() }
          : { count: 0, moment: this.rules.moment() }
      }
      if (ready.count === behind) {
        this.arithmetic.follow(ready.moment.takeUp(true))
        break
      }
      const until = Math.min(behind, ready.count + STEP.messages)
      yield* this.hearSilently(ready.moment, song.line, ready.count, until)
      ready = { count: until, moment: ready.moment }
    }
    // A complete pass may have sounded during preparation. Read the pace now.
    // The requested speed changes the next advance, never the place to resume.
    const place = change.place()
    const from = place.length === 0 || place[0] !== SONG ? asked.from : place[1]
    const training = trainingFor(song, asked, from, playing)
    const speed = training?.progress.speed ?? song.speed
    if (speed === preparedSpeed) change.follow()
    else accepted(playing.timeline.change({ ...asked, speed })).follow()
    // Preparation can take several blocks. Resetting any earlier lets the
    // still sounding song consume the first pulse of the new display.
    if (!song.line.pulses || restartPulse) this.pulses?.reset()
    this.now = { timeline: playing.timeline, plan: asked, song, again, training }
  }
}
