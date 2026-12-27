import { readPowerTab } from '../powertab-reader.mjs'
import { powerTabFirstBar, powerTabScore } from '../powertab-score.mjs'

// All written sources keep their original bytes next to the performance.
const textScores = ['.atex', '.alphatex']
const powerTab = '.ptb'
export const scoreExtensions = ['.gp', '.gp3', '.gp4', '.gp5', '.gpx', powerTab, '.musicxml', '.xml', '.mxl', ...textScores]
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

// The first binary importer reads a fixed-size GP header before it can
// reject the format. A short, valid AlphaTex fragment has no such header.
export function scoreSource(name, bytes, { engine, firstBar } = {}) {
  if (isPowerTab(name)) return powerTabCopy(engine, bytes, { firstBar }).bytes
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
