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

function unsupported() {
  throw new Error('이 파일의 파트별 표시 설정을 유지할 수 없어 트랙을 추가하지 않았습니다.')
}

// Copy the chosen track at the end of both the score and the parts. Retain
// additional bytes after the views and leave the previous undo entry intact.
function extend(bytes, first, count, index, partSize) {
  const end = first + count, tail = end + count * partSize
  if (bytes.byteLength < tail) unsupported()
  const result = new Uint8Array(bytes.length + 1 + partSize)
  result.set(bytes.subarray(0, end), 0)
  result[end] = bytes[first + index]
  if (partSize) {
    result.set(bytes.subarray(end, tail), end + 1)
    const part = end + index * partSize
    result.set(bytes.subarray(part, part + partSize), tail + 1)
  }
  result.set(bytes.subarray(tail), tail + 1 + partSize)
  return result
}

export function appendTrackView(views, count, index) {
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
  const next = extend(part, flagsAt, count, index, singles ? singleSize : 0)
  const updated = new DataView(next.buffer)
  if (singles) updated.setUint32(0, viewCount + 1)
  updated.setUint32(groupCountAt, count + 1)
  if (layout) views[layoutPath] = extend(layout, visibilityAt, count, index, singles ? 1 : 0)
  views[partPath] = next
}
