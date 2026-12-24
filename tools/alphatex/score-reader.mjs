// Reading a score needs neither the fonts nor the library that draw it, so this
// module also runs where they are not installed. engine.mjs draws.
import * as alphaTab from '@coderline/alphatab'

const alphaTexProgram = 25
const standardKit = 0

// alphaTex starts every track as the steel guitar, drums too, where that number
// would pick a TR-808 kit. Once read, it looks like a kit the score asks for.
class TexImporter extends alphaTab.importer.AlphaTexImporter {
  applyStaffNoteKind(staff, kind) {
    super.applyStaffNoteKind(staff, kind)
    const { playbackInfo } = staff.track
    if (staff.isPercussion && playbackInfo.program === alphaTexProgram) playbackInfo.program = standardKit
  }
}

export function readScore(source) {
  const settings = new alphaTab.Settings()
  if (source instanceof Uint8Array) {
    return { score: alphaTab.importer.ScoreLoader.loadScoreFromBytes(source, settings), settings }
  }
  const importer = new TexImporter()
  importer.logErrors = false
  importer.initFromString(source, settings)
  const score = importer.readScore()
  return { score, settings }
}
