// One file out of many, in the oldest form that every machine still opens:
// ustar, https://pubs.opengroup.org/onlinepubs/9799919799/utilities/pax.html#tag_20_94_13_06.
// Nothing in it tells of the machine or the day, so the same files give the same bytes.

/** A file of a release, by its path. */
export interface Parcel { readonly name: string; readonly data: Buffer }

const BLOCK = 512, LONGEST_NAME = 100, LONGEST_PREFIX = 155
/** The day that npm writes on every file, since some programs warn of 1970. */
const DAY = Date.UTC(1985, 9, 26, 8, 15) / 1000
const READABLE = 0o644
/** Plain letters only, and no step out of the folder. */
const PATH = /^[\w-][\w.-]*(\/[\w-][\w.-]*)*$/
/** Words as a piece of a path. */
export const inPath = (words: string): string => words.toLowerCase().replace(/[^a-z\d]+/g, '-')
const CHECKSUM = 148

function header(path: string, size: number): Buffer {
  if (!PATH.test(path)) throw new Error(`"${path}" cannot be a path in a release; write it with a-z, 0-9, ".", "-" and "_"`)
  // A long path is written in two pieces, the folders apart from the name.
  const cut = path.length > LONGEST_NAME ? path.indexOf('/', path.length - LONGEST_NAME - 1) : -1
  if (path.length - cut - 1 > LONGEST_NAME || cut > LONGEST_PREFIX) throw new Error(`"${path}" is too long for a path in a release`)
  const block = Buffer.alloc(BLOCK), octal = (n: number, digits: number) => n.toString(8).padStart(digits, '0')
  const fields: readonly (readonly [at: number, text: string])[] = [
    [0, path.slice(cut + 1)], [100, octal(READABLE, 7)], [108, octal(0, 7)], [116, octal(0, 7)], [124, octal(size, 11)], [136, octal(DAY, 11)],
    [CHECKSUM, ' '.repeat(8)], [156, '0'], [257, 'ustar'], [263, '00'], [329, octal(0, 7)], [337, octal(0, 7)], [345, path.slice(0, Math.max(0, cut))],
  ]
  for (const [at, text] of fields) block.write(text, at, 'latin1')
  // The sum of the block is reckoned with spaces in its own place.
  block.write(`${octal(block.reduce((sum, byte) => sum + byte, 0), 6)}\0 `, CHECKSUM, 'latin1')
  return block
}

export function tar(files: readonly Parcel[]): Buffer {
  const sorted = [...files].sort((a, b) => (a.name < b.name ? -1 : 1))
  // Many disks take Photo.jpg and photo.jpg for one file.
  const names = new Set(files.map(f => f.name.toLowerCase()))
  if (names.size < files.length) throw new Error('two files of a release have the same path')
  const blocks = sorted.flatMap(({ name, data }) => [header(name, data.length), data, Buffer.alloc((BLOCK - (data.length % BLOCK)) % BLOCK)])
  return Buffer.concat([...blocks, Buffer.alloc(2 * BLOCK)])
}
