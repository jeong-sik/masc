// Reading a score needs neither the fonts nor the library that draw it, so this
// module also runs where they are not installed. engine.mjs draws.
import * as alphaTab from '@coderline/alphatab'
import { parseAlphaTex } from './studio-web/score-formats.mjs'

export function readScore(source) {
  const settings = new alphaTab.Settings()
  if (source instanceof Uint8Array) {
    return { score: alphaTab.importer.ScoreLoader.loadScoreFromBytes(source, settings), settings }
  }
  return { score: parseAlphaTex(alphaTab, source, settings), settings }
}
