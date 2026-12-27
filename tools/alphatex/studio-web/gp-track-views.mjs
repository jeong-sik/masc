// alphaTab 1.8.4 PartConfiguration and LayoutConfiguration. There is a
// full-score view followed by one part per track in a GP7 export. Some
// files have only the full score. Never guess how a custom part is grouped.
const partPath = 'Content/PartConfiguration'
const layoutPath = 'Content/LayoutConfiguration'
const countSize = Uint32Array.BYTES_PER_ELEMENT
const groupCountAt = countSize + 1 // view count, multi-rest flag
const flagsAt = groupCountAt + countSize
const singleSize = 1 + countSize + 1 // multi-rest, group count, notation flags
const visibilityAt = countSize + 2 // zoom, view, multi-voice cursor
const visible = 0xff

export function notationFlags(staff) {
  return (staff.showStandardNotation ? 1 : 0) | (staff.showTablature ? 2 : 0)
    | (staff.showSlash ? 4 : 0) | (staff.showNumbered ? 8 : 0)
}

function unsupported() {
  throw new Error('이 파일의 파트별 표시 설정을 유지할 수 없어 트랙 구성을 바꾸지 않았습니다.')
}

// Each entry either names the old track or supplies a new instrument's
// notation. Preserve every existing part's raw bytes and the opaque suffix.
function remap(bytes, first, count, order, partSize, layout) {
  const end = first + count, tail = end + count * partSize
  if (bytes.byteLength < tail) unsupported()
  const delta = (order.length - count) * (1 + partSize)
  const result = new Uint8Array(bytes.length + delta)
  result.set(bytes.subarray(0, first))
  for (const [i, source] of order.entries()) {
    const part = first + order.length + i * partSize
    if (typeof source === 'number') {
      if (!Number.isInteger(source) || source < 0 || source >= count) unsupported()
      result[first + i] = bytes[first + source]
      const from = end + source * partSize
      if (partSize) result.set(bytes.subarray(from, from + partSize), part)
    } else {
      result[first + i] = layout ? visible : source.flags
      if (!partSize) continue
      if (layout) result[part] = visible
      else {
        new DataView(result.buffer).setUint32(part + 1, 1)
        result[part + 1 + countSize] = source.flags
      }
    }
  }
  result.set(bytes.subarray(tail), tail + delta)
  return result
}

export function arrangeTrackViews(views, count, order) {
  const part = views[partPath], layout = views[layoutPath]
  if (!part && !layout) return
  if (!part || part.byteLength < flagsAt + count) unsupported()
  const data = new DataView(part.buffer, part.byteOffset, part.byteLength)
  const viewCount = data.getUint32(0)
  if (data.getUint32(groupCountAt) !== count || (viewCount !== 1 && viewCount !== count + 1)) unsupported()
  const singles = viewCount > 1
  if (singles) {
    if (part.byteLength < flagsAt + count + count * singleSize) unsupported()
    for (let i = 0; i < count; i++) {
      if (data.getUint32(flagsAt + count + i * singleSize + 1) !== 1) unsupported()
    }
  }
  const next = remap(part, flagsAt, count, order, singles ? singleSize : 0, false)
  const updated = new DataView(next.buffer)
  if (singles) updated.setUint32(0, order.length + 1)
  updated.setUint32(groupCountAt, order.length)
  if (layout) views[layoutPath] = remap(layout, visibilityAt, count, order, singles ? 1 : 0, true)
  views[partPath] = next
}
