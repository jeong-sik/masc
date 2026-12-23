import type * as AlphaTabNs from '@coderline/alphatab'

type MidiEvent = AlphaTabNs.midi.MidiEvent

interface PlayedEvent {
  readonly event: MidiEvent
  readonly time: number
  readonly isMetronome: boolean
}

/** What the player goes through: events, the time of each, and how far they have been played. */
export interface PlayedPart {
  synthData: readonly PlayedEvent[]
  readonly endTime: number
  currentTime: number
  eventIndex: number
}

/** A song in the player. */
interface PlayedSong extends PlayedPart {
  readonly division: number
  readonly endTick: number
  readonly tempoChanges: readonly { readonly bpm: number; readonly ticks: number; readonly time: number }[]
  readonly playbackRangeStartTime: number
  readonly playbackRangeEndTime: number
}

// What alphaTab starts a channel with.
const NO_PARAMETER = 0xffff

/** The parts of the pinned alphaTab's player that its published types leave out. */
export interface PlayerParts {
  readonly sequencer: {
    readonly _mainState: PlayedSong
    /** What is played now: the song, or something in its place. */
    _currentState: PlayedPart
    readonly isFinished: boolean
    readonly metronomeChannel: number
    mainPlaybackRange: AlphaTabNs.synth.PlaybackRange | null
    playbackSpeed: number
    loadMidi(file: AlphaTabNs.midi.MidiFile): void
    fillMidiEventQueue(): void
    _tickPositionToTimePositionWithSpeed(song: Pick<PlayedSong, 'division' | 'tempoChanges'>, tick: number, speed: number): number
  }
  readonly synthesizer: {
    readonly _channels: { readonly channelList: readonly { mixVolume: number; midiRpn: number; midiData: number }[] } | null
    readonly _voices: readonly { playingChannel: number }[]
    dispatchEvent(event: PlayedEvent): void
    processMidiMessage(event: MidiEvent): void
    channelSetTuning(channel: number, semitones: number): void
    channelNoteOff(channel: number, key: number): void
    noteOffAll(immediate: boolean): void
    _metronomeChannel: number
    setupMetronomeChannel(channel: number): void
    channelSetPresetNumber(channel: number, preset: number, isDrums: boolean): void
  }
  readonly _notPlayedSamples: number
  _checkReadyForPlayback(): void
}

/** Gives every channel the instrument, levels, bend and tuning that it has after these events. */
export function setChannels(
  engine: typeof AlphaTabNs, synthesizer: PlayerParts['synthesizer'], played: readonly PlayedEvent[],
): void {
  const { ControlChangeEvent, ControllerType, PitchBendEvent, ProgramChangeEvent } = engine.midi
  synthesizer._channels?.channelList.forEach((state, channel) => {
    synthesizer.processMidiMessage(new ControlChangeEvent(0, 0, channel, ControllerType.ResetControllers, 0))
    synthesizer.processMidiMessage(new PitchBendEvent(0, 0, channel, 8192))
    // The reset leaves the tuning, and which parameter the next data is for.
    synthesizer.channelSetTuning(channel, 0)
    Object.assign(state, { midiRpn: NO_PARAMETER, midiData: 0 })
  })
  for (const { event } of played) {
    const stopsNotes = event instanceof ControlChangeEvent &&
      (event.controller === ControllerType.AllSoundOff || event.controller === ControllerType.AllNotesOff)
    if (!stopsNotes && (event instanceof ControlChangeEvent || event instanceof ProgramChangeEvent || event instanceof PitchBendEvent)) {
      synthesizer.processMidiMessage(event)
    }
  }
}

/** A place that is given in the time of another speed is less than this many milliseconds apart from its tick. */
export const ROUNDING = 1e-6

/**
 * Puts an edited song in the place of the one the player has, at the same moment
 * of it. alphaTab can only load a song from silence, which cuts every note that
 * sounds. Here those go on until the edited song ends them, and the next notes
 * are the edited ones. The two songs have the same tempos.
 */
export function swapSong(
  engine: typeof AlphaTabNs, synth: AlphaTabNs.synth.AlphaSynth, file: AlphaTabNs.midi.MidiFile,
): void {
  if (synth.state !== engine.synth.PlayerState.Playing) {
    // Nothing sounds, so it is loaded like any song. What the player has rendered
    // ahead of the old one is dropped with it. Loading leaves the channels as the
    // old song set them, and only the way back to its start resets them.
    const { playbackRange, timePosition } = synth
    synth.playbackRange = null
    synth.timePosition = 0
    synth.loadMidiFile(file)
    synth.playbackRange = playbackRange
    synth.timePosition = timePosition
    return
  }
  const { NoteEvent, NoteOnEvent } = engine.midi
  const player = synth as unknown as PlayerParts
  const { sequencer, synthesizer } = player
  // How often each key has been struck without a release. A release ends one of them.
  const keysDown = (events: PlayedSong['synthData']) => {
    const down = new Map<string, { readonly channel: number; readonly noteKey: number; strikes: number }>()
    for (const { event } of events) {
      if (!(event instanceof NoteEvent)) continue
      const { channel, noteKey } = event, name = `${channel} ${noteKey}`
      const key = down.get(name) ?? { channel, noteKey, strikes: 0 }
      down.set(name, key)
      if (event instanceof NoteOnEvent && event.noteVelocity > 0) key.strikes += 1
      else if (key.strikes > 0) key.strikes -= 1
    }
    return down
  }

  const before = sequencer._mainState
  const range = sequencer.mainPlaybackRange
  const sounding = keysDown(before.synthData.slice(0, before.eventIndex))
  // Just after a seek the events at that tick still wait, although their time has come.
  const tickOf = (events: PlayedSong['synthData'], at: 0 | -1) => events.filter(({ isMetronome }) => !isMetronome).at(at)?.event.tick
  const lastTick = tickOf(before.synthData.slice(0, before.eventIndex), -1) ?? -1
  const nextTick = tickOf(before.synthData.slice(before.eventIndex), 0) ?? Infinity
  sequencer.loadMidi(file)
  sequencer.mainPlaybackRange = range
  // Loads the instruments the edited song adds.
  player._checkReadyForPlayback()
  const after = sequencer._mainState
  after.currentTime = before.currentTime
  const next = after.synthData.findIndex(({ event, time }) =>
    event.tick >= nextTick || event.tick > lastTick && time > before.currentTime - ROUNDING)
  after.eventIndex = next < 0 ? after.synthData.length : next
  const played = after.synthData.slice(0, after.eventIndex)

  setChannels(engine, synthesizer, played)
  const kept = keysDown(played)
  for (const [name, { channel, noteKey, strikes }] of sounding) {
    for (let over = strikes - (kept.get(name)?.strikes ?? 0); over > 0; over -= 1) synthesizer.channelNoteOff(channel, noteKey)
  }
}
