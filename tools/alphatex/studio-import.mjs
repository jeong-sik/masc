import * as alphaTab from '@coderline/alphatab'
import { basename, extname } from 'node:path'
import { importDawproject } from './dawproject.mjs'
import { exportMidiSource, importMidiSource, midiSourceFromEvents, midiSourceInfo } from './midi-source.mjs'

export function blankBacking() {
  return exportMidiSource(midiSourceFromEvents([{ tick: 0, kind: 'meta', type: 0x2f, data: [] }], { ppq: 960 }))
}

export async function importBacking(name, original) {
  const extension = extname(name).toLowerCase()
  if (extension === '.dawproject') return importDawproject(name, original)
  if (['.mid', '.midi', '.rmi', '.rmid'].includes(extension)) {
    const source = importMidiSource(original)
    const info = midiSourceInfo(source)
    if (info.timing.kind !== 'ppq' || (info.format === 2 && info.patterns > 1)) {
      throw new Error('Use the MIDI source editor for SMPTE timing or independent format-2 patterns')
    }
    return { kind: 'midi', title: basename(name, extension) || name, bytes: original }
  }
  if (!['.gp', '.gp3', '.gp4', '.gp5', '.gpx'].includes(extension)) throw new Error('Choose a Guitar Pro, Standard MIDI or DAWproject file')
  const settings = new alphaTab.Settings()
  const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(original, settings)
  const midi = new alphaTab.midi.MidiFile()
  midi.format = alphaTab.midi.MidiFileFormat.MultiTrack
  const handler = new alphaTab.midi.AlphaSynthMidiFileHandler(midi, true)
  const generator = new alphaTab.midi.MidiFileGenerator(score, settings, handler)
  generator.generate()
  return { kind: 'gp', title: score.title || basename(name, extension), bytes: midi.toBinary(),
    trackNames: score.tracks.map(track => track.name), bars: generator.tickLookup.masterBars.map(bar => ({
      tick: bar.start, end: bar.end, index: bar.masterBar.index,
    })) }
}
