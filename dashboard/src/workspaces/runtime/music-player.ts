import type * as AlphaTabNs from '@coderline/alphatab'
import { ROUNDING, setChannels, type PlayedPart, type PlayerParts } from './music-song-swap'

const STEREO = 2
const NO_CHANNEL = -1
const MINUTE = 60_000
const QUARTERS_IN_WHOLE = 4

/**
 * A stretch of the sound, in which the song goes on from `time` at one speed. It begins
 * after `from` milliseconds of sound. The song stands still while a bar counts it in.
 */
interface Stretch {
  readonly from: number
  readonly time: number
  readonly speed: number
}

/** The time of a tick of the song, as alphaTab counts it. That goes through all tempos each time, so it gets only the one that holds. */
function timesIn(sequencer: PlayerParts['sequencer']): (tick: number) => number {
  const { division, tempoChanges } = sequencer._mainState
  const songs = [[], ...tempoChanges.map(change => [change])].map(tempo => ({ division, tempoChanges: tempo }))
  // Ticks are asked mostly in order.
  let begun = 0
  return tick => {
    while (begun < tempoChanges.length && tempoChanges[begun]!.ticks <= tick) begun += 1
    while (begun > 0 && tempoChanges[begun - 1]!.ticks > tick) begun -= 1
    return sequencer._tickPositionToTimePositionWithSpeed(songs[begun]!, tick, 1)
  }
}

/**
 * alphaTab's player, except that a repeated range goes on without a break, and so does the
 * song after a bar that counts it in. alphaTab waits until all it has rendered was heard
 * before it renders what comes next, and the sound card runs dry in between. Here the render
 * goes straight on, and the clock follows the sound. What was rendered is heard as it is: a
 * change holds from there on, and nothing that sounds is cut.
 */
export function studioSynth(
  engine: typeof AlphaTabNs, output: AlphaTabNs.synth.ISynthOutput, bufferTimeInMilliseconds: number,
): AlphaTabNs.synth.AlphaSynth {
  const { AlphaTabMetronomeEvent, TimeSignatureEvent } = engine.midi
  const { PlayerState } = engine.synth

  class StudioSynth extends engine.synth.AlphaSynth {
    private rendered = 0
    private stretch: Stretch = { from: 0, time: 0, speed: 1 }
    // Those that are rendered and not heard yet.
    private coming: readonly Stretch[] = []
    // The bar that counts the song in, until it is rendered.
    private count: PlayedPart | null = null
    private countVolume = 0

    constructor() {
      super(output, bufferTimeInMilliseconds)
      const { sequencer, synthesizer } = this.parts

      const load = sequencer.loadMidi.bind(sequencer)
      sequencer.loadMidi = file => {
        load(file)
        const song = sequencer._mainState, timeOf = timesIn(sequencer)
        // Its clicks go on in the beats of a meter after another has begun between two of them.
        const events = song.synthData.flatMap(({ event, isMetronome }) => (isMetronome ? [] : [event]))
        const meters = events.filter(event => event instanceof TimeSignatureEvent)
        const clicks = meters.flatMap(({ tick: from, numerator, denominatorIndex }, index) => {
          const beat = Math.trunc(song.division * QUARTERS_IN_WHOLE / 2 ** denominatorIndex)
          const until = meters[index + 1]?.tick ?? song.endTick
          return Array.from({ length: beat > 0 ? Math.ceil((until - from) / beat) : 0 }, (_, count) => {
            const tick = from + count * beat
            return new AlphaTabMetronomeEvent(0, tick, count % numerator, beat, timeOf(tick + beat) - timeOf(tick))
          })
        })
        // alphaTab adds the tempos up in one order for the events, and in another for the ends of a range.
        // An event at an end could be on either side of it.
        song.synthData = [...events, ...clicks]
          .map(event => ({ event, isMetronome: event instanceof AlphaTabMetronomeEvent, time: timeOf(event.tick) }))
          .sort((a, b) => a.time - b.time)
      }

      // alphaTab sets the volume of the clicks here, also that of one that sounds.
      synthesizer.setupMetronomeChannel = channel => {
        synthesizer._metronomeChannel = channel
        synthesizer.channelSetPresetNumber(channel, 0, true)
      }

      const fill = sequencer.fillMidiEventQueue.bind(sequencer)
      sequencer.fillMidiEventQueue = () => {
        const { count } = this, song = sequencer._mainState, part = count ?? song, { currentTime } = part
        // Counts for the clicks from here on. The last one of a count can still sound when the song begins.
        const clicks = synthesizer._channels?.channelList[sequencer.metronomeChannel]
        if (clicks) clicks.mixVolume = this.clickVolume
        sequencer._currentState = part
        fill()
        sequencer._currentState = song
        this.rendered += (part.currentTime - currentTime) / this.playbackSpeed
        if (count) {
          if (count.currentTime >= count.endTime) this.endCount(count)
        } else if (sequencer.isFinished && this.isLooping && this.playbackRange) this.startAgain()
      }
    }

    private get parts(): PlayerParts {
      return this as unknown as PlayerParts
    }

    private get clickVolume(): number {
      return this.count ? this.countInVolume : this.metronomeVolume
    }

    /** The bar that counts the song in is heard. */
    private get counting(): boolean {
      return this.stretch.speed === 0
    }

    /** The render goes in steps. The last one went over the end, and alphaTab leaves out what begins in it. */
    private finish(part: PlayedPart, end: number): void {
      const { synthesizer } = this.parts
      for (const played of part.synthData.slice(part.eventIndex)) {
        if (played.time >= end) break
        if (played.isMetronome) synthesizer.dispatchEvent(played)
        else synthesizer.processMidiMessage(played.event)
      }
    }

    /** The song goes on from `time`, and the render is `over` that already. */
    private goOn(time: number, over: number): void {
      const { playbackSpeed: speed } = this
      this.coming = [...this.coming, { from: this.rendered - over / speed, time, speed }]
      this.parts.sequencer._mainState.currentTime = time + over
    }

    private startAgain(): void {
      const { sequencer, synthesizer } = this.parts
      const song = sequencer._mainState
      const { playbackRangeStartTime: start, playbackRangeEndTime: end } = song
      this.finish(song, end)
      // What still sounds fades over the start, as it would after its release. What its channel does there is of the next notes.
      synthesizer.noteOffAll(false)
      for (const voice of synthesizer._voices) voice.playingChannel = NO_CHANNEL
      const first = song.synthData.findIndex(({ time }) => time >= start)
      song.eventIndex = first < 0 ? song.synthData.length : first
      setChannels(engine, synthesizer, song.synthData.slice(0, song.eventIndex))
      this.goOn(start, (song.currentTime - end) % (end - start))
    }

    /**
     * Counts one bar at the tempo and meter of the place the song goes on from, and in time with its
     * beats: between two of them the song begins in the last beat of the count, as far as it is.
     */
    private startCount(): void {
      const song = this.parts.sequencer._mainState, { currentTime: time } = song
      const last = <Event>(Kind: abstract new (...args: never[]) => Event) =>
        song.synthData.flatMap(played => (played.time <= time + ROUNDING && played.event instanceof Kind ? [played.event] : [])).at(-1)
      const beat = last(AlphaTabMetronomeEvent), beats = last(TimeSignatureEvent)?.numerator
      const tempo = song.tempoChanges.filter(change => change.time <= time + ROUNDING).at(-1)
      if (!beat || !beats || !tempo) return
      const perTick = MINUTE / tempo.bpm / song.division, length = beat.metronomeDurationInTicks * perTick
      const since = time - tempo.time + (tempo.ticks - beat.tick) * perTick
      this.count = {
        synthData: Array.from({ length: beats }, (_, index) => ({ event: beat, isMetronome: true, time: index * length })),
        eventIndex: 0,
        currentTime: 0,
        endTime: since > ROUNDING ? (beats - 1) * length + since : beats * length,
      }
      this.stretch = { from: this.rendered, time, speed: 0 }
    }

    private endCount(count: PlayedPart): void {
      this.finish(count, count.endTime)
      this.count = null
      this.goOn(this.parts.sequencer._mainState.currentTime, count.currentTime - count.endTime)
    }

    /** The song goes on from this place, and what was rendered ahead is dropped. */
    private moveTo(timePosition: number): void {
      const { counting } = this, { sequencer, synthesizer } = this.parts
      this.count = null
      super.timePosition = timePosition
      const song = sequencer._mainState, { currentTime, synthData } = song
      this.stretch = { from: this.rendered, time: currentTime, speed: this.playbackSpeed }
      this.coming = []
      // alphaTab leaves what lies just before the place to be played after it. A note would begin there that no later lap has.
      for (const { event, time } of synthData.slice(song.eventIndex)) {
        if (time > currentTime - ROUNDING) break
        song.eventIndex += 1
        if (!(event instanceof engine.midi.NoteOnEvent)) synthesizer.processMidiMessage(event)
      }
      // A song that is moved while it is counted in is counted in from its new place.
      if (counting && this.countInVolume > 0 && this.state === PlayerState.Playing) this.startCount()
    }

    protected override updateTimePosition(timePosition: number, isSeek: boolean): void {
      const heard = this.rendered - this.parts._notPlayedSamples / STEREO / this.output.sampleRate * 1000
      const begun = this.coming.filter(({ from }) => from <= heard)
      this.stretch = begun.at(-1) ?? this.stretch
      this.coming = this.coming.slice(begun.length)
      const { from, time, speed } = this.stretch
      super.updateTimePosition(isSeek ? timePosition : (time + (heard - from) * speed) / this.playbackSpeed, isSeek)
    }

    protected override updatePlaybackSpeed(value: number): void {
      if (this.state !== PlayerState.Playing) {
        super.updatePlaybackSpeed(value)
        return
      }
      const { sequencer } = this.parts
      sequencer.playbackSpeed = value
      if (!this.count) this.goOn(sequencer._mainState.currentTime, 0)
      // The place is the same, in the time of the new speed.
      this.updateTimePosition(this.timePosition, false)
    }

    protected override checkForFinish(): void {
      // A repeated range has no end, and a song that is counted in has not begun, unless an edit left nothing of it.
      if (this.isLooping && this.playbackRange || this.counting && !this.parts.sequencer.isFinished) return
      super.checkForFinish()
    }

    override play(): boolean {
      if (this.countInVolume > 0 && this.state === PlayerState.Paused) {
        // What was rendered ahead of a pause would be heard before the count.
        this.moveTo(this.timePosition)
        this.startCount()
      }
      return super.play()
    }

    override get timePosition(): number {
      return super.timePosition
    }

    // Every way to another place goes through here.
    override set timePosition(value: number) {
      // A range that begins at the place that is counted in gives it again. The count goes on then, until
      // some of the song is rendered, which could go over the end of the range.
      const goesOn = this.count && this.state === PlayerState.Playing &&
        Math.abs(value * this.playbackSpeed - this.stretch.time) < ROUNDING
      if (!goesOn) this.moveTo(value)
    }

    override get countInVolume(): number {
      return this.countVolume
    }

    // alphaTab does not hear of it, as it would count in by itself.
    override set countInVolume(value: number) {
      this.countVolume = value
      if (value === 0 && this.counting) this.moveTo(this.timePosition)
    }
  }
  return new StudioSynth()
}
