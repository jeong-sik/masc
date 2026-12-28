import * as alphaTab from '@coderline/alphatab'
import { readScore } from './score-reader.mjs'
import { scorePerformance } from './score-performance.mjs'
import { readMix } from './score-mix.mjs'

// The MIDI source document of a score, alphaTex or a Guitar Pro file. `tracks`
// keeps only those tracks' notes: the whole score is still played through, as a
// pickup or a grace note of one part moves the others.
export const scoreMidi = (source, options) => playScore(source, options).midi

export function playScore(source, { headings, encodedMix, ...options } = {}) {
  const written = readScore(source)
  headings?.apply(written.score)
  if (encodedMix !== undefined)
    options.mix = readMix(encodedMix, written.score.tracks.length, written.score.masterBars.length)
  return scorePerformance(alphaTab, written, options)
}
