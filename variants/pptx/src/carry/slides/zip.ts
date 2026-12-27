// The files of a presentation in one zip, as ISO/IEC 29500-2 packs them. They
// are stored as they are: a squeezed file can come out otherwise on another
// processor, and the pictures, which are most of it, are squeezed already.
// The numbers are those of https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT, 4.3.
import { crc32 } from 'node:zlib'
import type { Parcel } from '../tar.ts'

const FILE = 0x04034b50, LISTED = 0x02014b50, END = 0x06054b50
/** The version of the format that has folders, which every program reads. */
const VERSION = 20
/** 1980-01-01, the first day that a zip can tell. */
const DAY = 0x21

type Field = readonly [value: number, bytes: 2 | 4]
/** Numbers beside each other, each with its lowest byte first. */
function numbers(...fields: readonly Field[]): Buffer {
  const all = Buffer.alloc(fields.reduce((sum, [, bytes]) => sum + bytes, 0))
  let at = 0
  for (const [value, bytes] of fields) at = all.writeUIntLE(value, at, bytes)
  return all
}

/** The files keep their order, since some programs go by the first one. */
export function zip(files: readonly Parcel[]): Buffer {
  const packed: Buffer[] = [], list: Buffer[] = []
  let at = 0
  for (const { name, data } of files) {
    const path = Buffer.from(name), about = numbers([VERSION, 2], [0, 2], [0, 2], [0, 2], [DAY, 2], [crc32(data), 4], [data.length, 4], [data.length, 4], [path.length, 2], [0, 2])
    const file = [numbers([FILE, 4]), about, path, data]
    packed.push(...file)
    list.push(numbers([LISTED, 4], [VERSION, 2]), about, numbers([0, 2], [0, 2], [0, 2], [0, 4], [at, 4]), path)
    at += file.reduce((sum, piece) => sum + piece.length, 0)
  }
  const listed = Buffer.concat(list)
  return Buffer.concat([...packed, listed, numbers([END, 4], [0, 2], [0, 2], [files.length, 2], [files.length, 2], [listed.length, 4], [at, 4], [0, 2])])
}
