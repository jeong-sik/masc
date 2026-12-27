// Reading a score needs neither the fonts nor the library that draw it, so this
// module also runs where they are not installed. engine.mjs draws.
import * as alphaTab from '@coderline/alphatab'
import * as zip from 'fflate'
import { restorePitched, staffInput } from './studio-web/gp-staff-input.mjs'
import { parseAlphaTex } from './studio-web/score-formats.mjs'

export function readScore(source) {
  const settings = new alphaTab.Settings()
  if (source instanceof Uint8Array) {
    const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(source, settings)
    restorePitched(alphaTab, score, staffInput(zip, source, score))
    return { score, settings }
  }
  return { score: parseAlphaTex(alphaTab, source, settings), settings }
}
