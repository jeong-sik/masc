import { importMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { exportAsciiTab } from './ascii-tab.mjs'
import { openGpArchive } from './gp-archive.mjs'
import { compareWrittenScore, exportMusicXml } from './musicxml-export.mjs'
import { hasXmlOpening } from './musicxml-header.mjs'
import { parseAlphaTex, scoreExtensions, scoreSource } from './score-formats.mjs'

const utf8 = new TextEncoder()

// A TextEncoder supplied by the host and the score editor may live in
// different windows. Keep just the returned view, including byteOffset.
function scoreBytes(value, message) {
  if (!ArrayBuffer.isView(value) || Object.prototype.toString.call(value) !== '[object Uint8Array]' || !value.byteLength)
    throw new Error(message)
  return new Uint8Array(value.buffer, value.byteOffset, value.byteLength)
}

// ScoreLoader also tries AlphaTex after the binary importers. Check the
// selected format's signature before allowing it to read the payload.
function matchesHeader(extension, bytes) {
  switch (extension) {
    case '.gp':
    case '.mxl': return bytes[0] === 0x50 && bytes[1] === 0x4b
    case '.xml':
    case '.musicxml': return hasXmlOpening(bytes)
    case '.gpx': {
      const magic = String.fromCharCode(...bytes.subarray(0, 4))
      return magic === 'BCFS' || magic === 'BCFZ'
    }
    case '.gp3':
    case '.gp4':
    case '.gp5': {
      // A one-byte length precedes the fixed-width version string.
      const header = utf8.encode('FICHIER GUITAR PRO v' + extension.at(-1) + '.')
      return bytes[0] >= header.length && header.every((value, index) => value === bytes[index + 1])
    }
    default: return false
  }
}

function readInput(name, bytes, engine, zip) {
  const lower = typeof name === 'string' ? name.toLowerCase() : ''
  const extension = scoreExtensions.find(ext => lower.endsWith(ext))
  if (!extension) throw new Error('Guitar Pro, MusicXML 또는 AlphaTex 악보를 고르세요.')
  bytes = scoreBytes(bytes, '읽을 악보 데이터가 없습니다.')
  const source = scoreSource(name, bytes)
  if (typeof source === 'string') {
    if (!source.trim()) throw new Error('AlphaTex 악보가 비었습니다.')
  } else if (!matchesHeader(extension, bytes)) throw new Error('악보의 확장자와 파일 형식이 다릅니다.')
  const archive = openGpArchive(source, { engine, zip })
  const { tree, score } = archive.current
  if (extension === '.gp' && archive.converted || extension === '.mxl' && !archive.converted)
    throw new Error('GP와 압축 MusicXML의 확장자를 확인하세요.')
  if (score.tracks.length !== tree.order.length || score.masterBars.length !== tree.masters.length)
    throw new Error('다시 연 GP에서 트랙 또는 마디 수가 달라졌습니다.')
  return archive
}

function tabs(score, warnings) {
  const files = [], skipped = []
  for (const [index, track] of score.tracks.entries()) {
    const label = (index + 1) + '번 트랙' + (track.name ? ' (' + track.name + ')' : '')
    try {
      // exportAsciiTab re-reads the generated text and verifies tuning,
      // rhythm, frets and ties before returning it.
      const result = exportAsciiTab(score, { track: index })
      files.push(outputFile('-' + (index + 1) + '.txt', utf8.encode(result.text)))
      for (const warning of result.warnings) warnings.push(label + ' · ' + warning)
    } catch (error) {
      skipped.push(label + ' · 건너뛰었습니다. ' + error.message)
    }
  }
  if (!files.length) throw new Error(skipped.join('\n') || '텍스트 TAB으로 옮길 트랙이 없습니다.')
  if (score.title !== score.title.trim() || /[\r\n]/u.test(score.title))
    warnings.push('텍스트 TAB의 제목은 앞뒤 공백을 빼고 한 줄로 적습니다.')
  return { files, warnings: [...warnings, ...skipped] }
}

function alphaTex(score, engine) {
  const bytes = new engine.exporter.AlphaTexExporter().export(score, new engine.Settings())
  const reopened = parseAlphaTex(engine, scoreSource('check.atex', bytes))
  if (reopened.title !== score.title) throw new Error('다시 연 AlphaTex의 제목이 달라졌습니다.')
  compareWrittenScore(score, reopened)
  return bytes
}

function performance(archive, warnings) {
  // Export all parts in performance order, independent of audition solo/mute.
  const { bytes } = archive.performance()
  const { notes, events, diagnostics } = midiSourcePattern(importMidiSource(bytes))
  const tracks = events.filter(event => event.kind === 'meta' && event.type === 0x2f).length
  if (tracks !== archive.current.score.tracks.length || diagnostics.some(item => item.kind !== 'overlapping-key'))
    throw new Error('다시 연 MIDI의 트랙 수 또는 음표의 시작과 끝을 확인할 수 없습니다.')
  if (!notes.length) warnings.push('MIDI에 소리 나는 음표가 없습니다.')
  if (diagnostics.length) warnings.push('같은 채널에서 같은 음이 겹쳐 플레이어에 따라 길이가 달라질 수 있습니다.')
  return bytes
}

/** Convert a single local file. Only the caller owns paths and ZIP names. */
export function convertScore({ name, bytes, target, engine, zip }) {
  const archive = readInput(name, bytes, engine, zip)
  const { score } = archive.current
  const warnings = []
  if (archive.converted) warnings.push('악보를 GP 기보로 옮겼습니다. 원본의 인쇄 배치와 일부 주법이 달라질 수 있습니다.')
  if (target !== 'gp' && score.backingTrack) warnings.push('악보에 연결한 반주 파일은 포함되지 않습니다.')
  let output
  switch (target) {
    // openGpArchive already decoded these exact bytes. Never rebuild a GP
    // archive for a copy, including its unknown assets and layout files.
    case 'gp': output = archive.current.bytes; break
    case 'musicxml':
    case 'mxl':
      output = exportMusicXml(score, { engine, zip, compressed: target === 'mxl' })
      warnings.push('MusicXML에서는 일부 주법과 도표, 악기 효과와 인쇄 배치가 달라질 수 있습니다.')
      break
    case 'mid':
      output = performance(archive, warnings)
      warnings.push('MIDI는 트랙 이름과 연주 순서를 담습니다. 악보 제목, 운지와 기보는 생략합니다.')
      break
    case 'atex':
      output = alphaTex(score, engine)
      warnings.push('AlphaTex에서는 주석, 악기 효과와 인쇄 배치가 달라질 수 있습니다.')
      break
    case 'txt': return tabs(score, warnings)
    default: throw new Error('변환할 파일 형식을 선택하세요.')
  }
  return { files: [outputFile('.' + target, output)], warnings }
}

function outputFile(suffix, bytes) {
  return { suffix, bytes: scoreBytes(bytes, '저장할 변환 결과가 없습니다.') }
}
