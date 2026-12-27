// All written sources keep their original bytes next to the performance.
const textScores = ['.atex', '.alphatex']
export const scoreExtensions = ['.gp', '.gp3', '.gp4', '.gp5', '.gpx', '.musicxml', '.xml', '.mxl', ...textScores]

// The first binary importer reads a fixed-size GP header before it can
// reject the format. A short, valid AlphaTex fragment has no such header.
export function scoreSource(name, bytes) {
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
