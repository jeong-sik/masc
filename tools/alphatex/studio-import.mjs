import { basename, extname } from 'node:path'
import { importDawproject } from './dawproject.mjs'
import { exportMidiSource, importMidiSource, midiSourceFromEvents, midiSourceInfo } from './midi-source.mjs'
import { defaultGpEncoding, gpBinaryFile, isPowerTab, powerTabCopy, scoreExtensions, scoreSource } from './studio-web/score-formats.mjs'
import { scorePerformance } from './score-performance.mjs'
import { mixPath } from './score-mix.mjs'
import { decodeExpression, expressionPath } from './score-expression.mjs'

export function blankBacking() {
  return exportMidiSource(midiSourceFromEvents([{ tick: 0, kind: 'meta', type: 0x2f, data: [] }], { ppq: 960 }))
}

async function powerTab(original, firstBar) {
  const engine = await import('@coderline/alphatab')
  try { return { engine, ...powerTabCopy(engine, original, { firstBar }) } }
  catch (error) {
    // Preserve the structured choice for command clients. The installed
    // worker otherwise treats an error with a code as an OS failure.
    if (error.code === 'PTB_FIRST_BAR') error.studioCode = error.code
    throw error
  }
}

// Keep the uploaded file under its original name. A GP copy is derived
// from that file and the saved pickup decision, never from playback MIDI.
export async function importedNotation({ kind, sourceName, firstBar }, original, gpBytes) {
  if (kind !== 'gp' || !isPowerTab(sourceName)) return {}
  const bytes = gpBytes ?? (await powerTab(original, firstBar)).bytes
  const name = basename(sourceName, extname(sourceName)) + '.gp'
  return { gpSource: { name, data: Buffer.from(bytes).toString('base64') },
    ...(firstBar === undefined ? {} : { firstBar }) }
}

export async function importBacking(name, original, { firstBar, gpEncoding = defaultGpEncoding } = {}) {
  const extension = extname(name).toLowerCase()
  if (firstBar !== undefined && !isPowerTab(name)) throw new Error('PowerTab에서만 첫 마디 길이를 선택할 수 있습니다.')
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
    throw new Error('Choose a Guitar Pro, PowerTab 1.7, MusicXML, AlphaTex, Standard MIDI or DAWproject file')
  const { score, midi, bars, gpBytes, warnings } = await playImportedScore(name, original, { firstBar, gpEncoding })
  return { kind: 'gp', title: score.title || basename(name, extname(name)), bytes: exportMidiSource(midi),
    trackNames: score.tracks.map(track => track.name), bars, ...(gpBinaryFile(name) && { gpEncoding }),
    ...(gpBytes ? { gpBytes, warnings, firstBar } : {}) }
}

// TAB positions in a new MIDI copy must follow the same shifted, repeated
// attacks and port assignments as the backing generated on import.
export async function playImportedScore(name, original, { firstBar, gpEncoding, ...options } = {}) {
  if (isPowerTab(name)) {
    const { engine, score, bytes, warnings } = await powerTab(original, firstBar)
    // The converter already reopened and checked these exact GP bytes.
    const played = scorePerformance(engine, { score, settings: new engine.Settings() },
      { ...options, preserveSilentTracks: true })
    return { ...played, gpBytes: bytes, warnings }
  }
  const extension = extname(name).toLowerCase()
  // Every Studio request loads this module, and only this one needs the score engine.
  const { playScore } = await import('./score-midi.mjs')
  const source = ['.xml', '.musicxml', '.mxl'].includes(extension)
    ? await (await import('./musicxml-source.mjs')).musicXmlSource(original)
    : { bytes: scoreSource(name, original, { gpEncoding }) }
  let sound
  if (extension === '.gp' && original[0] === 0x50 && original[1] === 0x4b) {
    const { withScoreFiles } = await import('./score-archive.mjs')
    sound = await withScoreFiles(original, async (read, has) => ({
      encodedMix: has(mixPath) ? await read(mixPath) : undefined,
      expression: has(expressionPath) ? decodeExpression(await read(expressionPath)) : undefined,
    }))
  }
  return playScore(source.bytes, { ...options, preserveSilentTracks: true, headings: source.headings, ...sound })
}
