export interface NoteTiming {
  ppq: number
  tick: number
  duration: number
  tempos: ReadonlyArray<{ tick: number; bpm: number }>
}

export interface NoteSound {
  program: number
  level: number
  pan: number
}

export function studioNotePreview(
  engine: typeof import('@coderline/alphatab'), channel: number, { program, level, pan }: NoteSound,
  pitch: number, velocity: number, timing?: NoteTiming,
) {
  const file = new engine.midi.MidiFile()
  if (timing) file.division = timing.ppq
  const writer = new engine.midi.AlphaSynthMidiFileHandler(file)
  const duration = timing?.duration ?? file.division / 2
  let initialBpm = 120
  if (timing) {
    for (const tempo of timing.tempos) {
      if (tempo.tick <= timing.tick) initialBpm = tempo.bpm
      else if (tempo.tick < timing.tick + duration) writer.addTempo(tempo.tick - timing.tick, tempo.bpm)
      else break
    }
  }
  writer.addTempo(0, initialBpm)
  writer.addProgramChange(0, 0, channel, program)
  writer.addControlChange(0, 0, channel, engine.midi.ControllerType.VolumeCoarse, level)
  writer.addControlChange(0, 0, channel, engine.midi.ControllerType.PanCoarse, pan)
  writer.addNote(0, 0, duration, pitch, velocity, channel)
  writer.finishTrack(0, duration)
  return file
}
