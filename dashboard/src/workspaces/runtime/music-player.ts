import type * as AlphaTabNs from '@coderline/alphatab'
import { ROUNDING, setChannels, type PlayerParts } from './music-song-swap'

const STEREO = 2
const NO_CHANNEL = -1

/** A stretch of the sound, in which the song goes on from `time`. It begins after `from` milliseconds of sound. */
interface Stretch {
  readonly from: number
  readonly time: number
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
 * alphaTab's player, except that a repeated range goes on without a break. alphaTab
 * waits until all it has rendered was heard before it renders what comes next, and
 * the sound card runs dry in between. Here the render goes straight on, and the
 * clock follows the sound.
 */
export function studioSynth(
  engine: typeof AlphaTabNs, output: AlphaTabNs.synth.ISynthOutput, bufferTimeInMilliseconds: number,
): AlphaTabNs.synth.AlphaSynth {
  class StudioSynth extends engine.synth.AlphaSynth {
    private rendered = 0
    private stretch: Stretch = { from: 0, time: 0 }
    // Those that are rendered and not heard yet.
    private coming: readonly Stretch[] = []

    constructor() {
      super(output, bufferTimeInMilliseconds)
      const { sequencer } = this.parts

      const load = sequencer.loadMidi.bind(sequencer)
      sequencer.loadMidi = file => {
        load(file)
        const song = sequencer._mainState, timeOf = timesIn(sequencer)
        // alphaTab adds the tempos up in one order for the events, and in another for the ends of a range.
        // An event at an end could be on either side of it.
        song.synthData = song.synthData
          .map(({ event, isMetronome }) => ({ event, isMetronome, time: timeOf(event.tick) }))
          .sort((a, b) => a.time - b.time)
      }

      const fill = sequencer.fillMidiEventQueue.bind(sequencer)
      sequencer.fillMidiEventQueue = () => {
        const { currentTime } = sequencer._mainState
        fill()
        this.rendered += (sequencer._mainState.currentTime - currentTime) / this.playbackSpeed
        if (sequencer.isFinished && this.isLooping && this.playbackRange) this.startAgain()
      }
    }

    private get parts(): PlayerParts {
      return this as unknown as PlayerParts
    }

    private startAgain(): void {
      const { sequencer, synthesizer } = this.parts
      const song = sequencer._mainState
      const { playbackRangeStartTime: start, playbackRangeEndTime: end } = song
      // The render goes in steps. The last one went over the end, and alphaTab leaves out what begins in it.
      for (const { event, time } of song.synthData.slice(song.eventIndex)) {
        if (time >= end) break
        synthesizer.processMidiMessage(event)
      }
      // What still sounds fades over the start, as it would after its release. What its channel does there is of the next notes.
      synthesizer.noteOffAll(false)
      for (const voice of synthesizer._voices) voice.playingChannel = NO_CHANNEL
      const first = song.synthData.findIndex(({ time }) => time >= start)
      song.eventIndex = first < 0 ? song.synthData.length : first
      setChannels(engine, synthesizer, song.synthData.slice(0, song.eventIndex))
      const over = (song.currentTime - end) % (end - start)
      song.currentTime = start + over
      this.coming = [...this.coming, { from: this.rendered - over / this.playbackSpeed, time: start }]
    }

    protected override updateTimePosition(timePosition: number, isSeek: boolean): void {
      const heard = this.rendered - this.parts._notPlayedSamples / STEREO / this.output.sampleRate * 1000
      const begun = this.coming.filter(({ from }) => from <= heard)
      this.stretch = begun.at(-1) ?? this.stretch
      this.coming = this.coming.slice(begun.length)
      const { from, time } = this.stretch
      super.updateTimePosition(isSeek ? timePosition : time / this.playbackSpeed + heard - from, isSeek)
    }

    protected override checkForFinish(): void {
      // A repeated range has no end.
      if (!this.isLooping || !this.playbackRange) super.checkForFinish()
    }

    override get timePosition(): number {
      return super.timePosition
    }

    // Every way to another place goes through here, and drops what was rendered ahead.
    override set timePosition(value: number) {
      super.timePosition = value
      const { sequencer, synthesizer } = this.parts
      const song = sequencer._mainState, { currentTime, synthData } = song
      this.stretch = { from: this.rendered, time: currentTime }
      this.coming = []
      // alphaTab leaves what lies just before the place to be played after it. A note would begin there that no later lap has.
      for (const { event, time } of synthData.slice(song.eventIndex)) {
        if (time > currentTime - ROUNDING) break
        song.eventIndex += 1
        if (!(event instanceof engine.midi.NoteOnEvent)) synthesizer.processMidiMessage(event)
      }
    }
  }
  return new StudioSynth()
}
