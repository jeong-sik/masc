import type * as AlphaTabNs from '@coderline/alphatab'

type MidiEvent = AlphaTabNs.midi.MidiEvent

/** A song in the player: its events, the time of each, and how far they have been played. */
interface PlayedSong {
  readonly synthData: readonly { readonly event: MidiEvent; readonly time: number; readonly isMetronome: boolean }[]
  currentTime: number
  eventIndex: number
}

/** The parts of the pinned alphaTab's player that its published types leave out. */
interface PlayerParts {
  readonly sequencer: {
    readonly _mainState: PlayedSong
    mainPlaybackRange: AlphaTabNs.synth.PlaybackRange | null
    loadMidi(file: AlphaTabNs.midi.MidiFile): void
  }
  readonly synthesizer: {
    readonly _channels: { readonly channelList: readonly unknown[] } | null
    processMidiMessage(event: MidiEvent): void
    channelNoteOff(channel: number, key: number): void
  }
  _checkReadyForPlayback(): void
}

/**
 * Puts an edited song in the place of the one the player has, at the same moment
 * of it. alphaTab can only load a song from silence, which cuts every note that
 * sounds. Here those go on until the edited song ends them, and the next notes
 * are the edited ones. The two songs have the same tempos.
 */
export function swapSong(
  engine: typeof AlphaTabNs, synth: AlphaTabNs.synth.AlphaSynth, file: AlphaTabNs.midi.MidiFile,
): void {
  const { ControlChangeEvent, ControllerType, NoteEvent, NoteOnEvent, PitchBendEvent, ProgramChangeEvent } = engine.midi
  const player = synth as unknown as PlayerParts
  const { sequencer, synthesizer } = player
  const keysDown = (events: PlayedSong['synthData']) => {
    const down = new Map<string, AlphaTabNs.midi.NoteEvent>()
    for (const { event } of events) {
      if (!(event instanceof NoteEvent)) continue
      const key = `${event.channel} ${event.noteKey}`
      if (event instanceof NoteOnEvent && event.noteVelocity > 0) down.set(key, event)
      else down.delete(key)
    }
    return down
  }

  const before = sequencer._mainState
  const range = sequencer.mainPlaybackRange
  const sounding = keysDown(before.synthData.slice(0, before.eventIndex))
  // Just after a seek the events at that tick still wait, although their time has come.
  const nextTick = before.synthData.slice(before.eventIndex).find(({ isMetronome }) => !isMetronome)?.event.tick ?? Infinity
  sequencer.loadMidi(file)
  sequencer.mainPlaybackRange = range
  // Loads the instruments the edited song adds.
  player._checkReadyForPlayback()
  const after = sequencer._mainState
  after.currentTime = before.currentTime
  const next = after.synthData.findIndex(({ event, time }) => event.tick >= nextTick || time >= before.currentTime)
  after.eventIndex = next < 0 ? after.synthData.length : next
  const played = after.synthData.slice(0, after.eventIndex)

  // Every channel gets the instrument, levels and bend it would have had by now.
  synthesizer._channels?.channelList.forEach((_, channel) => {
    synthesizer.processMidiMessage(new ControlChangeEvent(0, 0, channel, ControllerType.ResetControllers, 0))
    synthesizer.processMidiMessage(new PitchBendEvent(0, 0, channel, 8192))
  })
  for (const { event } of played) {
    const stopsNotes = event instanceof ControlChangeEvent &&
      (event.controller === ControllerType.AllSoundOff || event.controller === ControllerType.AllNotesOff)
    if (!stopsNotes && (event instanceof ControlChangeEvent || event instanceof ProgramChangeEvent || event instanceof PitchBendEvent)) {
      synthesizer.processMidiMessage(event)
    }
  }
  const kept = keysDown(played)
  for (const [key, { channel, noteKey }] of sounding) if (!kept.has(key)) synthesizer.channelNoteOff(channel, noteKey)
}
