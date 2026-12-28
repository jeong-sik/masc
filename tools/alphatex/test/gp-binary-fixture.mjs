// A single whole note on the first guitar string. Build the fields read by
// Gp3To5Importer so the fixture contains no third-party score or encoder.
export function gpBinaryFixture(version = 5, text = [0xc7, 0xd1, 0xb1, 0xdb], cues) {
  const data = [], gp5 = version === 5
  const fill = (size, byte = 0) => data.push(...Array(size).fill(byte))
  const integer = value => data.push(value, value >>> 8, value >>> 16, value >>> 24)
  function field(bytes = []) {
    integer(bytes.length + 1)
    data.push(bytes.length, ...bytes)
  }
  function fixed(size, bytes) {
    data.push(bytes.length, ...bytes)
    fill(size - bytes.length)
  }
  const label = new TextEncoder().encode('FICHIER GUITAR PRO v' + version + (gp5 ? '.10' : '.00'))
  fixed(30, label)
  field(text) // title
  field()
  field([...text, 0x20, 0x41]) // artist
  for (let index = 0; index < (gp5 ? 6 : 5); index++) field() // remaining credits
  integer(0) // notices
  if (!gp5) data.push(0) // triplet feel
  if (version >= 4) {
    integer(1) // lyrics on the first track, starting in the first bar
    const lyrics = cues ?? text
    for (let verse = 0; verse < 5; verse++) {
      integer(1)
      integer(verse ? 0 : lyrics.length)
      if (!verse) data.push(...lyrics)
    }
  }
  if (gp5) {
    fill(19) // GP 5.10 equalizer
    fill(28 + 2) // page dimensions and header flags
    for (let line = 0; line < 10; line++) field()
    field() // tempo label
  }
  integer(120)
  if (gp5) data.push(0)
  integer(0) // key
  if (version >= 4) data.push(0)
  for (let channel = 0; channel < 4 * 16; channel++) {
    integer(25)
    data.push(12, 8)
    fill(6)
  }
  if (gp5) {
    fill(19 * 2, 0xff) // no jumps
    fill(4)
  }
  integer(1) // bar
  integer(1) // track
  data.push(cues ? 0x23 : 3, 4, 4) // meter present, optional section, 4/4
  if (cues) {
    field([0x41, 0x20, ...cues])
    fill(4) // section color
  }
  if (gp5) fill(4 + 3) // beam groups, endings, feel and padding
  data.push(gp5 ? 8 : 0)
  fixed(40, text)
  for (const value of [6, 64, 59, 55, 50, 45, 40, 0]) integer(value)
  for (const value of [1, 1, 2, 24, 0]) integer(value) // port, channels, frets, capo
  fill(4) // track color
  if (gp5) {
    data.push(3) // show score and TAB
    fill(4 + 12 + 10 + 2) // bank, clefs and track settings
    fill(16 + 4) // RSE bank and equalizer
    field()
    field()
    data.push(0) // bar padding
  }
  integer(1) // first voice, one beat
  data.push(cues ? 4 : 0, 0xfe) // whole note
  if (cues) field([0x42, 0x20, ...cues])
  data.push(0x40, 0x20, 1, 3) // high E string, fret 3
  if (gp5) {
    fill(1 + 2) // accidental and beaming flags
    integer(0) // empty second voice
  }
  return Uint8Array.from(data)
}
