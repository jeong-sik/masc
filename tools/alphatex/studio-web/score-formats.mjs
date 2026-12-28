import { readPowerTab } from '../powertab-reader.mjs'
import { powerTabFirstBar, powerTabScore } from '../powertab-score.mjs'

// All written sources keep their original bytes next to the performance.
const textScores = ['.atex', '.alphatex']
const gpBinaryExtensions = ['.gp3', '.gp4', '.gp5']
const powerTab = '.ptb'
export const scoreExtensions = ['.gp', ...gpBinaryExtensions, '.gpx', powerTab, '.musicxml', '.xml', '.mxl', ...textScores]
export const isPowerTab = name => typeof name === 'string' && name.toLowerCase().endsWith(powerTab)

// A TextEncoder supplied by the host and the score editor may live in
// different windows. Keep just the returned view, including byteOffset.
export function scoreBytes(value, message) {
  if (!ArrayBuffer.isView(value) || Object.prototype.toString.call(value) !== '[object Uint8Array]' || !value.byteLength)
    throw new Error(message)
  return new Uint8Array(value.buffer, value.byteOffset, value.byteLength)
}

function powerTabDocument(engine, bytes) {
  if (!engine?.Settings) throw new Error('PowerTab을 열려면 기보 엔진이 필요합니다.')
  const data = scoreBytes(bytes, '읽을 PowerTab 악보 데이터가 없습니다.')
  if (data.byteLength > new engine.Settings().importer.maxDecodingBufferSize)
    throw new Error('PowerTab 파일이 기보 엔진의 읽기 한도를 넘습니다.')
  return readPowerTab(data)
}

export function powerTabPreview(engine, bytes) {
  return powerTabFirstBar(engine, powerTabDocument(engine, bytes))
}

export function powerTabCopy(engine, bytes, { firstBar } = {}) {
  const copy = powerTabScore(engine, powerTabDocument(engine, bytes), { firstBar })
  const notice = 'PowerTab 1.7 악보를 GP 사본으로 옮겼습니다. 인쇄 배치와 일부 주법은 달라질 수 있습니다.'
  return { ...copy, warnings: [notice, ...copy.warnings] }
}

export const defaultGpEncoding = 'windows-1252'
export const gpTextEncodings = new Map([
  [defaultGpEncoding, '서유럽 · Windows-1252'], ['euc-kr', '한국어 · EUC-KR / Windows-949'],
  ['utf-8', '유니코드 · UTF-8'], ['shift_jis', '일본어 · Shift_JIS'],
  ['gbk', '중국어 간체 · GBK'], ['gb18030', '중국어 · GB18030'], ['big5', '중국어 번체 · Big5'],
  ['windows-1250', '중앙유럽 · Windows-1250'], ['windows-1251', '키릴 문자 · Windows-1251'],
  ['windows-1253', '그리스어 · Windows-1253'], ['windows-1254', '터키어 · Windows-1254'],
  ['windows-1255', '히브리어 · Windows-1255'], ['windows-1256', '아랍어 · Windows-1256'],
  ['windows-1257', '발트어 · Windows-1257'], ['windows-1258', '베트남어 · Windows-1258'],
  ['windows-874', '태국어 · Windows-874'],
])

export const gpBinaryFile = name => gpBinaryExtensions.some(ext => name.toLowerCase().endsWith(ext))

// Keep the code page with the binary input. It must never reach the UTF-8
// GPIF reader when the editor reopens the copy or applies an edit.
export class GpBinarySource {
  constructor(name, bytes, encoding = defaultGpEncoding) {
    // The length-prefixed version occupies a fixed 30-byte field.
    const length = bytes[0]
    const version = String.fromCharCode(...bytes.subarray(1, 1 + length))
    const match = /^FICHIER GUITAR PRO v([345])\.\d+$/u.exec(version)
    if (length > 30 || bytes.length < 31 || !match || match[1] !== name.at(-1))
      throw new Error('GP 파일의 버전과 확장자를 확인하세요.')
    if (!gpTextEncodings.has(encoding)) throw new Error('목록에서 GP 문자셋을 고르세요.')
    try { new TextDecoder(encoding) }
    catch (cause) { throw new Error('이 환경에서 읽을 수 없는 문자셋입니다. ' + gpTextEncodings.get(encoding), { cause }) }
    this.bytes = bytes
    this.encoding = encoding
  }

  read(engine) {
    const settings = new engine.Settings()
    settings.importer.gp3To5encoding = this.encoding
    const score = engine.importer.ScoreLoader.loadScoreFromBytes(this.bytes, settings)
    if (!score.masterBars.length || !score.tracks.length) throw new Error('GP 파일에 마디나 트랙이 없습니다.')
    return { score, settings }
  }
}

// The first binary importer reads a fixed-size GP header before it can
// reject the format. A short, valid AlphaTex fragment has no such header.
export function scoreSource(name, bytes, { engine, firstBar, gpEncoding } = {}) {
  if (isPowerTab(name)) return powerTabCopy(engine, bytes, { firstBar }).bytes
  if (name && gpBinaryFile(name)) return new GpBinarySource(name, bytes, gpEncoding)
  if (!name || !textScores.some(extension => name.toLowerCase().endsWith(extension))) return bytes
  return new TextDecoder('utf-8', { fatal: true }).decode(bytes)
}

const alphaTexProgram = 25
const standardKit = 0

// alphaTex starts every track as the steel guitar, drums too, where that
// number would pick a TR-808 kit. Change only the initial default. Explicit
// program changes on the beats must still select the requested kit.
export function parseAlphaTex(engine, source, settings = new engine.Settings()) {
  class TexImporter extends engine.importer.AlphaTexImporter {
    applyStaffNoteKind(staff, kind) {
      super.applyStaffNoteKind(staff, kind)
      const { playbackInfo } = staff.track
      if (staff.isPercussion && playbackInfo.program === alphaTexProgram) playbackInfo.program = standardKit
    }
  }
  const importer = new TexImporter()
  importer.logErrors = false
  importer.initFromString(source, settings)
  return importer.readScore()
}
