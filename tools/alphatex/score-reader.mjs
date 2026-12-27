// Reading a score needs neither the fonts nor the library that draw it, so this
// module also runs where they are not installed. engine.mjs draws.
import * as alphaTab from '@coderline/alphatab'
import * as zip from 'fflate'
import { readStudioScore } from './studio-web/gp-staff-input.mjs'
import { GpBinarySource, parseAlphaTex } from './studio-web/score-formats.mjs'

export function readScore(source) {
  if (source instanceof GpBinarySource) return source.read(alphaTab)
  const settings = new alphaTab.Settings()
  if (source instanceof Uint8Array) {
    const score = readStudioScore(alphaTab, zip, source, settings)
    return { score, settings }
  }
  return { score: parseAlphaTex(alphaTab, source, settings), settings }
}
