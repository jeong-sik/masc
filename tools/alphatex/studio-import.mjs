import { basename, extname } from 'node:path'
import { importDawproject } from './dawproject.mjs'
import { exportMidiSource, importMidiSource, midiSourceFromEvents, midiSourceInfo } from './midi-source.mjs'
import { scoreExtensions, scoreSource } from './studio-web/score-formats.mjs'
import { mixPath } from './score-mix.mjs'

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
  if (!scoreExtensions.includes(extension))
    throw new Error('Choose a Guitar Pro, MusicXML, AlphaTex, Standard MIDI or DAWproject file')
  // Every Studio request loads this module, and only this one needs the score engine.
  const { playScore } = await import('./score-midi.mjs')
  const source = ['.xml', '.musicxml', '.mxl'].includes(extension)
    ? await (await import('./musicxml-source.mjs')).musicXmlSource(original)
    : { bytes: scoreSource(name, original) }
  let encodedMix
  if (extension === '.gp' && original[0] === 0x50 && original[1] === 0x4b) {
    const { withScoreFiles } = await import('./score-archive.mjs')
    encodedMix = await withScoreFiles(original, (read, has) => has(mixPath) ? read(mixPath) : undefined)
  }
  const { score, midi, bars } = playScore(source.bytes, { preserveSilentTracks: true, headings: source.headings, encodedMix })
  return { kind: 'gp', title: score.title || basename(name, extname(name)), bytes: exportMidiSource(midi),
    trackNames: score.tracks.map(track => track.name), bars }
}
