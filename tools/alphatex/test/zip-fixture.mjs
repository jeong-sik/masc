import { crc32, deflateRawSync } from 'node:zlib'

// Construct independent DEFLATE archives, including intentionally duplicate
// central directory entries and malformed metadata for boundary tests.
export function zip(entries) {
  const contents = [], directory = []
  let offset = 0
  for (const { name, text, size, checksum, mode, store = false } of entries) {
    const file = Buffer.from(name), raw = Buffer.from(text), compressed = store ? raw : deflateRawSync(raw)
    const local = Buffer.alloc(30), record = Buffer.alloc(46)
    local.writeUInt32LE(0x04034b50); local.writeUInt16LE(20, 4); local.writeUInt16LE(store ? 0 : 8, 8)
    local.writeUInt32LE(checksum ?? crc32(raw), 14); local.writeUInt32LE(compressed.length, 18)
    local.writeUInt32LE(size ?? raw.length, 22); local.writeUInt16LE(file.length, 26)
    record.writeUInt32LE(0x02014b50); record.writeUInt16LE(0x314, 4)
    local.copy(record, 6, 4, 30); record.writeUInt32LE((mode ?? 0) * 65536, 38); record.writeUInt32LE(offset, 42)
    contents.push(local, file, compressed); directory.push(record, file)
    offset += local.length + file.length + compressed.length
  }
  const central = Buffer.concat(directory), footer = Buffer.alloc(22)
  footer.writeUInt32LE(0x06054b50); footer.writeUInt16LE(entries.length, 8); footer.writeUInt16LE(entries.length, 10)
  footer.writeUInt32LE(central.length, 12); footer.writeUInt32LE(offset, 16)
  return Buffer.concat([...contents, central, footer])
}
