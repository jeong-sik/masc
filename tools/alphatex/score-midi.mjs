import * as alphaTab from '@coderline/alphatab'
import { readScore } from './score-reader.mjs'
import { scorePerformance } from './score-performance.mjs'

// The MIDI source document of a score, alphaTex or a Guitar Pro file. `tracks`
// keeps only those tracks' notes: the whole score is still played through, as a
// pickup or a grace note of one part moves the others.
export const scoreMidi = (source, options) => playScore(source, options).midi

export function playScore(source, options) {
  return scorePerformance(alphaTab, readScore(source), options)
}
