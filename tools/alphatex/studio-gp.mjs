import { constants } from 'node:buffer'
import * as engine from '@coderline/alphatab'
import * as xml from '@xmldom/xmldom'
import * as zip from 'fflate'
import { playScore } from './score-midi.mjs'
import { writeGpScore } from './studio-gp-writer.mjs'

export function guitarProBytes(song) {
  return writeGpScore({ engine, zip, xml }, song, { maxLength: constants.MAX_STRING_LENGTH, read: playScore }).bytes
}
