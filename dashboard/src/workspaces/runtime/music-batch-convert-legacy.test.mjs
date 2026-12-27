// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { convertScore } from '../../../../tools/alphatex/studio-web/batch-convert.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'

// One whole note on the top string. The three binary formats differ in
// their credit fields, lyrics, page setup, playback and voice records.
function binaryGp(version) {
  const five = version === 5
  const data = []
  const pad = size => data.push(...new Uint8Array(size))
  function words(...numbers) {
    for (const n of numbers) data.push(n & 255, n >>> 8 & 255, n >>> 16 & 255, n >>> 24)
  }
  function text(value, width) {
    const bytes = zip.strToU8(value)
    if (!width) words(bytes.length + 1)
    data.push(bytes.length, ...bytes)
    if (width) pad(width - bytes.length)
  }
  text('FICHIER GUITAR PRO v' + version + '.00', 30)
  text('Test ' + version)
  for (let i = 0; i < (five ? 8 : 7); i++) text('')
  words(0) // No notices.
  if (!five) data.push(0) // Straight eighths.
  if (version >= 4) pad(4 + 5 * 8) // No lyric lines.
  if (five) {
    pad(28 + 2)
    for (let i = 0; i < 11; i++) text('') // Page labels and tempo label.
  }
  words(120, 0)
  if (version >= 4) data.push(0)
  words(25)
  data.push(12, 8)
  pad(6 + 63 * 12) // Finish the 64 playback records.
  if (five) {
    data.push(...new Uint8Array(19 * 2).fill(255)) // No jump destinations.
    pad(4)
  }
  words(1, 1) // Bars and tracks.
  data.push(3, 4, 4)
  if (five) pad(4 + 3) // Beam groups, endings, feel and padding.
  data.push(five ? 8 : 0)
  text('Lead', 40)
  words(6, 64, 59, 55, 50, 45, 40, 0) // String count and seven tuning slots.
  words(1, 1, 2, 24, 0, 0) // Port, channels, frets, capo and colour.
  if (five) {
    data.push(3) // Standard notation and TAB.
    pad(4 + 3 * 4 + 12 + 16) // Staff, clefs and RSE bank.
    data.push(0) // Start of the bar.
  }
  words(1)
  data.push(0, 254, 64, 32, 1, 3) // Whole, first string, normal note, fret three.
  if (five) pad(1 + 2 + 4) // Note flags, beam flags and empty second voice.
  return Uint8Array.from(data)
}

const sector = 4096

// Put just a synthetic GPIF score in an uncompressed GPX filesystem.
function gpx() {
  const editor = openGpArchive('\\title "Test 6" . :1 3.1', { engine, zip })
  const xml = zip.unzipSync(editor.current.bytes)['Content/score.gpif']
  const blocks = Math.ceil(xml.length / sector)
  const bytes = new Uint8Array(4 + sector * (2 + blocks))
  bytes.set(zip.strToU8('BCFS'))
  const disk = bytes.subarray(4)
  const entry = new DataView(disk.buffer, disk.byteOffset + sector, sector)
  entry.setUint32(0, 2, true)
  disk.set(zip.strToU8('score.gpif'), sector + 4)
  entry.setUint32(140, xml.length, true)
  for (let i = 0; i < blocks; i++) entry.setUint32(148 + 4 * i, 2 + i, true)
  disk.set(xml, sector * 2)
  return bytes
}

// Encode the blank first sector by doubling a run of zeros. Use literal
// bytes for the directory and the GPIF so the fixture needs no GPX writer.
function packedGpx() {
  const source = gpx()
  const bytes = new Uint8Array(8 + Math.ceil(source.length * 11 / 8))
  bytes.set(zip.strToU8('BCFZ'))
  new DataView(bytes.buffer).setUint32(4, source.length, true)
  let bit = 8 * 8
  function write(value, width) {
    for (let i = width - 1; i >= 0; i--, bit++) bytes[bit >>> 3] |= ((value >>> i) & 1) << (7 - bit % 8)
  }
  function literal(value) {
    write(0b010, 3) // Literal marker followed by a little-endian count of one.
    write(value, 8)
  }
  for (const byte of source.subarray(0, 5)) literal(byte) // BCFS and the first zero.
  for (let size = 1; size < sector; size *= 2) {
    const width = Math.log2(size) + 1
    write(1, 1)
    write(width, 4)
    // Offset and length are both powers of two, least significant bit first.
    write(1, width)
    write(1, width)
  }
  for (const byte of source.subarray(4 + sector)) literal(byte)
  return bytes.subarray(0, Math.ceil(bit / 8))
}

it('opens the compressed GPX block stream and preserves its title and note in GP', () => {
  const input = packedGpx()
  const { files } = convertScore({ name: 'compressed.gpx', bytes: input, target: 'gp', engine, zip })
  const saved = openGpArchive(files[0].bytes, { engine, zip })
  expect(saved.converted).toBe(false)
  expect(saved.current.score.title).toBe('Test 6')
  expect(saved.current.score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0].realValue).toBe(67)
})

it.each([3, 4, 5, 6])('opens the new GP from a one-note version %i input without touching the original', version => {
  const name = version === 6 ? 'short.GPX' : 'short.gp' + version
  const bytes = version === 6 ? gpx() : binaryGp(version)
  const before = bytes.slice()
  const { files, warnings } = convertScore({ name, bytes, target: 'gp', engine, zip })
  expect(bytes).toEqual(before)
  expect(warnings.length).toBeGreaterThan(0)
  expect(files.map(f => f.suffix)).toEqual(['.gp'])
  const reopened = openGpArchive(files[0].bytes, { engine, zip })
  expect(reopened.converted).toBe(false)
  const { score } = reopened.current
  expect(score.title).toBe('Test ' + version)
  expect(score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0])
    .toMatchObject({ string: 6, fret: 3, realValue: 67 })
  expect(() => convertScore({ name, bytes: before.subarray(0, 36), target: 'gp', engine, zip })).toThrow()
})
