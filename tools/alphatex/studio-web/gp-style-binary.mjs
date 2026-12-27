// GP's BinaryStylesheet is an ordered list. Leave strings (including header
// templates), colours and all unrelated values exactly as they arrived.
const flag = 0, int = 1, string = 3
const countBytes = Int32Array.BYTES_PER_ELEMENT
const textBytes = Int16Array.BYTES_PER_ELEMENT
const size = new Map([[flag, 1], [int, 4], [2, 4], [4, 8], [5, 8], [6, 16], [7, 4]])
const decoder = new TextDecoder('utf-8', { fatal: true })
const encoder = new TextEncoder()

function records(bytes) {
  const source = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  let index = 0
  function take(length) {
    const start = index
    if (length < 0 || index + length > source.byteLength)
      throw new Error('GP 악보 스타일이 잘렸거나 길이가 잘못됐습니다.')
    index += length
    return start
  }
  const count = source.getInt32(take(countBytes))
  if (count < 0) throw new Error('GP 악보 스타일의 항목 수를 읽을 수 없습니다.')
  const rows = new Map()
  for (let i = 0; i < count; i++) {
    const length = source.getUint8(take(1))
    const offset = take(length)
    const key = decoder.decode(bytes.subarray(offset, index))
    if (!key || rows.has(key)) throw new Error('GP 악보 스타일에 비었거나 중복된 항목이 있습니다.')
    const type = source.getUint8(take(1))
    const width = type === string ? source.getInt16(take(textBytes)) : size.get(type)
    if (width === undefined) throw new Error('GP 악보 스타일에 길이를 알 수 없는 자료형이 있습니다.')
    rows.set(key, { type, at: take(width) })
  }
  return { rows, end: index }
}

export function patchStyle(bytes = new Uint8Array(countBytes), edits) {
  const { rows, end } = records(bytes)
  const updates = [], added = []
  let extra = 0
  for (const [key, value] of edits) {
    const row = rows.get(key)
    const type = typeof value === 'boolean' ? flag : int
    if (row) {
      if (row.type !== type || type === flag && bytes[row.at] > 1)
        throw new Error('GP 악보 스타일의 ' + key + ' 형식이 다릅니다.')
      updates.push({ ...row, value })
    } else {
      const name = encoder.encode(key)
      const entry = new Uint8Array(1 + name.length + 1 + size.get(type))
      entry[0] = name.length
      entry.set(name, 1)
      entry[1 + name.length] = type
      added.push(entry)
      updates.push({ at: end + extra + 2 + name.length, type, value })
      extra += entry.length
    }
  }
  const out = new Uint8Array(bytes.length + extra)
  const data = new DataView(out.buffer)
  out.set(bytes.subarray(0, end))
  data.setInt32(0, rows.size + added.length)
  let at = end
  for (const entry of added) {
    out.set(entry, at)
    at += entry.length
  }
  out.set(bytes.subarray(end), at)
  for (const item of updates) {
    if (item.type === flag) data.setUint8(item.at, Number(item.value))
    else data.setInt32(item.at, item.value)
  }
  return out
}
