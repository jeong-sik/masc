// The player as a page uses it. The page says which song it wants to hear, how, and from where. The
// player reads the song, brings the instruments, and tells the audio thread.
import { parseUserAgent } from 'detect-browser'
import program from 'virtual:masc-sound'
import workletUrl from './worklet.ts?worker&url'
import { backingParts, backingPath, checkBacking, recordingGain, type Backing } from './backing'
import type { Progress, Where } from './core'
import { OUTPUT_GAIN, PLAYER, type Setup, type ToAudio, type ToPage } from './protocol'
import { checkedMastering, type Mastering } from './mastering'
import { playingMidi } from './smf'
import { instrumentsOf, NO_COUNT_IN, playbackTiming, songOf, type Instrument, type Pulse, type Song, type TempoMap, type Wish } from './song'

export type { Pulse } from './song'

/** A SoundFont, and the name that the player keeps it under. */
export interface FontFile {
  readonly id: string
  readonly bytes: Uint8Array
}

export interface Listener {
  /** The song that was asked for begins. */
  began(): void
  /** The tick that is heard. */
  place(tick: number): void
  /** The practice pass that reached the speakers. */
  practice?(progress: Progress): void
  /** An audible position, including silent beats during the count-in. */
  pulse?(pulse: Pulse): void
  /** The song came to its end. */
  ended(): void
  /** So many instruments are still on their way. What plays goes on until they are here. */
  loading(count: number): void
  /** What was asked for cannot be heard. `playing` says whether the song before it goes on. */
  failed(error: Error, playing: boolean): void
}

/** Makes the song, as a MIDI file. */
export type Make = () => Promise<Uint8Array>

const nameOf = ({ bank, program: number }: Instrument) => `${bank}:${number}`

// ---- The audio context ----

interface Shared {
  readonly context: AudioContext
  readonly positionTime: () => number
  readonly level: AudioNode
  readonly module: Promise<void>
  readonly awake: Set<MusicPlayer>
}

/** One for the page. It rests while no player needs it, and the listener's click wakes it. */
let shared: Shared | null = null

// The suspended context can register the processor. Its node, output and
// instruments belong to a play request, which alone may resume the device.
interface Standby {
  readonly owner: MusicPlayer
  readonly context: AudioContext
  module?: Promise<void>
}
let standby: Standby | null = null

// The song is made in larger pieces so that a busy moment of the computer is not heard.
const newContext = () => new AudioContext({ latencyHint: 'playback' })

// https://bugzilla.mozilla.org/show_bug.cgi?id=2087988
// These Linux builds can block the page inside either output clock query
// (getOutputTimestamp and outputLatency). Probing it can itself hang.
// The rendering clock there can lead the speakers by the output latency.
// Firefox 164 and the patched ESR keep device timing.
function positionClock(context: AudioContext): () => number {
  const agent = globalThis.navigator?.userAgent
  const browser = agent ? parseUserAgent(agent) : null
  if (browser?.type === 'browser' && browser.os === 'Linux' && browser.name === 'firefox') {
    const major = Number(browser.version.split('.')[0])
    if (major >= 159 && major <= 163) return () => context.currentTime
  }
  return () => context.getOutputTimestamp().contextTime ?? 0
}

function discard(context: AudioContext): void {
  if (standby?.context !== context) return
  standby = null
  if (context.state !== 'closed') {
    void context.close().catch((error: unknown) => console.warn('[music] Could not close the unused audio context', error))
  }
}

function discardUnused(owner: MusicPlayer): void {
  if (standby?.owner === owner) discard(standby.context)
}

async function registerPlayer(context: AudioContext): Promise<void> {
  await context.audioWorklet.addModule(workletUrl)
}

function preparePlayer(prepared: Standby): void {
  const { context } = prepared
  if (standby !== prepared || context.state !== 'suspended' || (typeof document !== 'undefined' && document.hidden)) return
  const module = registerPlayer(context)
  prepared.module = module
  void module.catch((error: unknown) => {
    // A player that already claimed this context observes the same promise
    // in room(). Otherwise let the first click start with a fresh context.
    if (standby !== prepared) return
    discard(context)
    console.warn('[music] Could not prepare the audio thread', error)
  })
  // Reuse the page's single in-flight download. A failed load clears it.
  void arithmeticProgram().catch((error: unknown) => console.warn('[music] Could not prepare sound arithmetic', error))
}

function prepareContext(owner: MusicPlayer): void {
  if (shared || standby || (typeof document !== 'undefined' && document.hidden)) return
  if (typeof AudioContext === 'undefined' || typeof AudioWorkletNode === 'undefined' || 'missing' in program) return
  try {
    const context = newContext()
    const prepared = { owner, context }
    standby = prepared
    // A browser may already be starting the device. Only a later gesture
    // can resume it. A failed preparation must not break that gesture.
    void context.suspend().then(() => preparePlayer(prepared), (error: unknown) => {
      // Playback or unmount can take ownership before suspend settles.
      if (standby?.context !== context) return
      discard(context)
      console.warn('[music] Could not suspend the prepared audio context', error)
    })
  } catch (error) {
    discardUnused(owner)
    console.warn('[music] Audio preparation failed. Playback will initialise on demand.', error)
  }
}

function room() {
  if (shared !== null) return shared
  if (typeof AudioWorkletNode === 'undefined') {
    throw new Error('이 주소에서는 브라우저가 재생을 허락하지 않습니다. localhost나 https:// 주소로 열어 주세요.')
  }
  const prepared = standby?.context.state === 'closed' ? null : standby
  const context = prepared?.context ?? newContext()
  standby = null
  const module = (prepared?.module ?? registerPlayer(context)).catch((error: unknown) => {
    // A context does not ask again for a file that it could not read. The next click makes a new one.
    if (shared?.context === context) shared = null
    void context.close().catch((reason: unknown) => console.warn('[music] Could not close the failed audio context', reason))
    throw error
  })
  const level = context.createGain()
  level.gain.value = OUTPUT_GAIN
  level.connect(context.destination)
  shared = { context, positionTime: positionClock(context), level, module, awake: new Set() }
  return shared
}

function rest(player: MusicPlayer): void {
  if (shared === null) return
  shared.awake.delete(player)
  if (shared.awake.size === 0) void shared.context.suspend()
}

let arithmetic: Promise<ArrayBuffer> | null = null

export function arithmeticProgram(): Promise<ArrayBuffer> {
  if ('missing' in program) return Promise.reject(new Error(`이 대시보드는 음악 재생기 없이 빌드됐습니다. ${program.missing}`))
  const { url } = program
  arithmetic ??= fetch(url).then(answer => {
    if (!answer.ok) throw new Error(`음악 재생기를 받지 못했습니다. (${answer.status})`)
    return answer.arrayBuffer()
  }).catch((error: unknown) => {
    arithmetic = null
    throw error
  })
  return arithmetic
}

// ---- One player ----

interface Line {
  readonly node: AudioWorkletNode
  /** The instruments that the audio thread has or that are on their way. */
  readonly instruments: Map<string, Promise<void>>
  /** The fonts that it has. */
  readonly fonts: Set<string>
}

interface Report extends Where {
  readonly at: number
}

interface VisualMetronome {
  /** Ignore any queued messages from before the display was switched on. */
  readonly from: number
  readonly waiting: Array<Extract<ToPage, { kind: 'pulse' }>>
  ending: boolean
  silent: boolean
}

/** Where a song begins, and whether a bar may be counted before it. */
interface Start {
  readonly tick: number
  readonly counts: boolean
}

export class MusicPlayer {
  private line: Promise<Line> | null = null
  /** Settles when no song is being made. */
  private made: Promise<void> = Promise.resolve()
  private readonly midi = playingMidi()
  private songs = 0
  /** The song that was last told to begin. What is still said of an earlier one is old. */
  private begun = 0
  /** A change keeps the clock. A new play replaces it and discards reports from the previous one. */
  private sounding: TempoMap | null = null
  private backing: Backing | null = null
  private backingId = 0
  private backingNode: AudioWorkletNode | null = null
  private backingGain = recordingGain(1)
  private master: Mastering | null = null
  /** Where the next song begins, unless it goes on in the place of one that plays. */
  private start: Start | null = null
  /** The count before the song is heard. */
  private counting = false
  private visual: VisualMetronome | null = null
  /** Places that are not heard yet, and the last one that is. */
  private reports: Report[] = []
  private heard: Report | null = null
  private progress: Progress | undefined
  private coming = 0
  private tick = 0
  private picture = 0

  constructor(
    private readonly listener: Listener,
    private readonly fontWith: (instrument: Instrument) => Promise<FontFile>,
  ) {}

  setMastering(settings: Mastering | null): void {
    const next = settings === null ? null : checkedMastering(settings)
    this.master = next
    const line = this.line
    void line?.then(({ node }) => {
      if (this.line === line && next === this.master) this.post(node, { kind: 'mastering', settings: next })
    }, () => undefined)
  }

  /** Only the local audio thread gets the recording. The next play or change
   * builds the time mapping from the same MIDI and tempo map as the notes. */
  setBacking(input: Omit<Backing, 'id'> | null): void {
    const old = this.backing
    const id = old && old.clip === input?.clip ? old.id : ++this.backingId
    const next = input && { ...input, id }
    if (next) checkBacking(next)
    if (this.backingNode && next?.id !== old?.id) this.sendBacking(this.backingNode, next)
    this.backing = next
  }

  setBackingVolume(volume: number): void {
    this.backingGain = recordingGain(volume)
    if (this.backingNode && this.backing) this.post(this.backingNode, { kind: 'backingGain', gain: this.backingGain })
  }

  get backingTime(): number | null {
    if (this.start !== null) return null
    const place = this.heard?.backing
    return place && place.id === this.backing?.id ? place.seconds : null
  }

  private sendBacking(node: AudioWorkletNode, track: Backing | null): void {
    if (!track) {
      this.post(node, { kind: 'backing', audio: null })
      return
    }
    // A transfer must not detach the original used by the waveform.
    const channels = track.clip.channels.map(channel => channel.slice())
    const audio = { id: track.id, clip: { sampleRate: track.clip.sampleRate, channels }, gain: this.backingGain }
    this.post(node, { kind: 'backing', audio }, channels.map(channel => channel.buffer))
  }

  private preparation: ReturnType<typeof setTimeout> | undefined

  /** Leave the project-opening event before asking for a silent context. */
  prepare(): void {
    if (shared || standby || this.preparation !== undefined) return
    this.preparation = setTimeout(() => {
      this.preparation = undefined
      prepareContext(this)
    }, 0)
  }

  /** Plays the song from a tick on. */
  play(make: Make, wish: Wish, tick: number): void {
    this.start = { tick, counts: true }
    void this.tell(make, wish)
  }

  /** Goes on with this song, or with this way to play it, where the music is. */
  change(make: Make, wish: Wish): void {
    if (this.start !== null || (this.sounding && !this.visual?.ending)) void this.tell(make, wish)
  }

  /** Goes on from another tick. A bar is counted before it only while one is counted. */
  move(make: Make, wish: Wish, tick: number): void {
    if (!this.busy) return
    if (this.start === null) this.listen()
    this.start = { tick, counts: this.start?.counts ?? this.counting }
    void this.tell(make, wish)
  }

  /** Stops the sound, and forgets what was on its way. */
  stop(): void {
    this.songs += 1
    this.start = null
    this.midi.clear()
    this.quiet()
    void this.line?.then(({ node }) => this.post(node, { kind: 'stop' }), () => undefined)
  }

  /** Nothing is heard from this player any more. */
  close(): void {
    clearTimeout(this.preparation)
    this.preparation = undefined
    discardUnused(this)
    this.backing = null
    this.master = null
    this.disconnect()
  }

  private disconnect(): void {
    this.stop()
    this.backingNode = null
    const { line } = this
    this.line = null
    rest(this)
    void line?.then(({ node }) => {
      this.post(node, { kind: 'close' })
      node.disconnect()
    }, () => undefined)
  }

  private get busy(): boolean {
    return this.start !== null || this.sounding !== null
  }

  /** Of all that is asked for, only the last is heard. */
  private async tell(make: Make, wish: Wish): Promise<void> {
    const id = ++this.songs
    const latest = () => id === this.songs
    try {
      const { context, awake } = room()
      // Only the click that asked for the sound may wake it, so nothing is awaited before.
      // After the last listener left there may still be a suspend in flight.
      const woken = awake.size > 0 && context.state === 'running' ? undefined : context.resume()
      awake.add(this)
      this.line ??= this.open()
      // Songs are made one at a time, and of those that wait only the last.
      const making = this.made.then(() => (latest() ? make() : null))
      // Queue the next maker behind completion, without retaining another file.
      this.made = making.then(() => undefined, () => undefined)
      const [midi, line] = await Promise.all([making, this.line, woken])
      if (midi === null || !latest()) return
      const smf = this.midi.read(midi)
      const { map, speed } = playbackTiming(smf, context.sampleRate, wish)
      const countIn = wish.countIn && (this.start?.counts ?? this.counting)
      const parts = backingParts(smf, this.backing)
      let score = songOf(id, parts, map, { ...wish, speed, countIn }, this.start?.tick ?? this.tick)
      await Promise.all(instrumentsOf(score).map(instrument => this.bring(line, instrument)))
      // The song that was to be changed can have ended meanwhile.
      if (!latest() || !this.busy || (this.start === null && this.visual?.ending)) return
      const continueInPlace = this.start === null && this.sounding?.sameClock(map)
      if (this.start === null) {
        // A change can finish an ongoing count-in, but a new play would
        // repeat it. The song may also have begun while the font loaded.
        this.listen()
        if (countIn && this.heard && (!continueInPlace || !this.counting)) score = { ...score, countIn: NO_COUNT_IN }
      }
      const song = this.backing
        ? { ...score, backing: backingPath(this.backing, smf, map, context.sampleRate) } : score
      if (this.backingNode !== line.node) {
        if (this.backing) this.sendBacking(line.node, this.backing)
        this.backingNode = line.node
      }
      if (continueInPlace) {
        this.post(line.node, { kind: 'change', song })
        this.display(song)
      } else {
        // The most recent audible frame can be newer than the last screen refresh.
        const { heard, sounding } = this
        const tick = this.start?.tick ?? (sounding && heard && heard.frame !== null ? sounding.tickAt(heard.frame) : this.tick)
        this.begin(line.node, song, map, tick)
      }
    } catch (error) {
      if (!latest()) return
      const playing = this.start === null && this.sounding !== null
      if (!playing) this.stop()
      this.listener.failed(error instanceof Error ? error : new Error(String(error)), playing)
    }
  }

  private display(song: Song): void {
    if (!song.line.pulses || !this.listener.pulse) this.visual = null
    else this.visual ??= { from: song.id, waiting: [], ending: false, silent: false }
  }

  private begin(node: AudioWorkletNode, song: Song, map: TempoMap, tick: number): void {
    this.post(node, { kind: 'play', song, from: map.frameAt(tick) })
    this.tick = tick
    this.begun = song.id
    this.start = null
    this.counting = song.countIn.end > 0
    this.quiet()
    this.sounding = map
    this.display(song)
    this.follow()
    this.listener.began()
  }

  private async open(): Promise<Line> {
    try {
      const { context, level, module } = room()
      const [bytes] = await Promise.all([arithmeticProgram(), module])
      const setup: Setup = { program: bytes }
      // A module that failed while it was read has made no such processor, and this throws.
      const node = new AudioWorkletNode(context, PLAYER, { numberOfInputs: 0, outputChannelCount: [2], processorOptions: setup })
      node.port.onmessage = ({ data }: MessageEvent<ToPage>) => this.hear(data)
      node.onprocessorerror = () => this.fail(new Error('소리 스레드가 멈췄습니다.'))
      if (this.master) this.post(node, { kind: 'mastering', settings: this.master })
      node.connect(level)
      return { node, instruments: new Map(), fonts: new Set() }
    } catch (error) {
      this.line = null
      rest(this)
      throw error
    }
  }

  /** Each instrument is brought once. */
  private bring(line: Line, instrument: Instrument): Promise<void> {
    const name = nameOf(instrument)
    const known = line.instruments.get(name)
    if (known !== undefined) return known
    const brought = this.fetch(line, instrument).catch((error: unknown) => {
      line.instruments.delete(name)
      throw error
    })
    line.instruments.set(name, brought)
    return brought
  }

  private async fetch({ node, fonts }: Line, instrument: Instrument): Promise<void> {
    this.listener.loading((this.coming += 1))
    try {
      const { id, bytes } = await this.fontWith(instrument)
      if (!fonts.has(id)) {
        // The audio thread gets a copy to keep, and so does not have to make one.
        const own = bytes.slice()
        this.post(node, { kind: 'font', id, bytes: own }, [own.buffer])
        fonts.add(id)
      }
      this.post(node, { kind: 'instrument', font: id, ...instrument })
    } finally {
      this.listener.loading((this.coming -= 1))
    }
  }

  private post(node: AudioWorkletNode, message: ToAudio, given: Transferable[] = []): void {
    node.port.postMessage(message, given)
  }

  private hear(message: ToPage): void {
    switch (message.kind) {
      case 'pulse':
        if (!this.visual || this.start !== null || message.song < this.visual.from) return
        this.visual.waiting.push(message)
        this.listen(true)
        return
      case 'place':
        // An old audio block may still be in transit when the page stops or seeks.
        if (!this.sounding || this.start !== null || message.where.song < this.begun) return
        this.reports.push({ at: message.at, ...message.where })
        // A hidden page draws no pictures, and the places would pile up.
        this.listen(true)
        return
      case 'ended':
        // The next song may have begun, or be about to.
        if (!this.sounding || this.start !== null || message.song < this.begun) return
        // A short last beat can still be in the output device. A hidden
        // page draws no pictures, so it must still be allowed to finish.
        if (this.visual?.waiting.length && typeof document !== 'undefined' && !document.hidden) {
          this.visual.ending = true
          document.addEventListener('visibilitychange', this.finishHidden)
          this.listen(true)
        } else this.finish()
        return
      case 'silent':
        if (this.visual?.ending) this.visual.silent = true
        if (!this.busy) rest(this)
        return
      case 'failed':
        this.fail(new Error(message.why))
        return
      default:
        return message satisfies never
    }
  }

  private readonly finishHidden = (): void => {
    if (this.start === null && this.visual?.ending && document.hidden) this.finish()
  }

  private finish(): void {
    if (this.visual?.silent) rest(this)
    // Invalidate a change still making a replacement when the song ended.
    // Its late answer must not refill the reader or fetch instruments.
    this.songs += 1
    this.midi.clear()
    this.quiet()
    this.listener.ended()
  }

  /** The audio thread can do nothing more for this player. The next song gets a new one. */
  private fail(error: Error): void {
    // Recreate the audio thread on the next play with the same local file.
    this.disconnect()
    this.listener.failed(error, false)
  }

  private quiet(): void {
    this.sounding = null
    if (this.visual?.ending) document.removeEventListener('visibilitychange', this.finishHidden)
    this.visual = null
    this.reports = []
    this.heard = null
    this.progress = undefined
    cancelAnimationFrame(this.picture)
  }

  /** Match the reports and visual beats to the clock chosen for this device. */
  private listen(notify = false): void {
    if (shared === null || (!this.reports.length && !this.visual?.waiting.length)) return
    const now = shared.positionTime() * shared.context.sampleRate
    while (this.reports.length > 0 && this.reports[0]!.at <= now) this.heard = this.reports.shift()!
    if (this.heard && this.heard.frame !== null) this.counting = false
    const visual = this.visual
    if (!notify || !visual || this.start !== null) return
    while (visual.waiting.length && visual.waiting[0]!.at <= now) {
      const { pulse } = visual.waiting.shift()!
      if (!pulse.counting) this.counting = false
      this.listener.pulse?.(pulse)
      if (this.visual !== visual || this.start !== null) return
    }
    if (visual.ending && !visual.waiting.length) this.finish()
  }

  private follow(): void {
    this.picture = requestAnimationFrame(() => {
      this.listen(true)
      // While the music is about to begin elsewhere, the page shows that place.
      if (this.heard !== null && this.start === null) this.show(this.heard)
      if (this.sounding) this.follow()
    })
  }

  private show({ frame, practice }: Report): void {
    const map = this.sounding
    if (map === null || frame === null) return
    // A whole pass can fit between two pictures at the very same tick.
    if (practice && (!this.progress || this.progress.speed !== practice.speed || this.progress.pass !== practice.pass)) {
      this.listener.practice?.(practice)
    }
    this.progress = practice
    const tick = map.tickAt(frame)
    if (tick === this.tick) return
    this.tick = tick
    this.listener.place(tick)
  }
}
