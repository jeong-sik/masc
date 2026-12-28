// GP PartConfiguration and LayoutConfiguration. There is a
// full-score view followed by one part per track in a GP7 export. Some
// files have only the full score. Never guess how a custom part is grouped.
const partPath = 'Content/PartConfiguration'
const layoutPath = 'Content/LayoutConfiguration'
export const stylePath = 'Content/BinaryStylesheet'
const paths = [partPath, layoutPath]
const basename = path => path.split(/[\\/]/u).at(-1).toLowerCase()
const names = new Set(paths.map(basename))
const countSize = Uint32Array.BYTES_PER_ELEMENT
const groupCountAt = countSize + 1 // view count, multi-rest flag
const flagsAt = groupCountAt + countSize
const singleSize = 1 + countSize + 1 // multi-rest, group count, notation flags
const visibilityAt = countSize + 2 // zoom, view, multi-voice cursor
const visible = 0xff

// The GP reader resolves view files by basename. With another copy in a
// different directory, rewriting the canonical one could update the wrong part.
export function trackViews(files, scorePath) {
  if (!files || scorePath !== 'Content/score.gpif') return null
  for (const path of Object.keys(files)) {
    if (!paths.includes(path) && names.has(basename(path))) return null
  }
  const views = {}
  for (const path of paths) views[path] = files[path] && Uint8Array.from(files[path])
  // A second possible stylesheet prevents style edits alone, without
  // blocking tab or part changes. Draft bytes never alias an older edit.
  const ambiguous = Object.keys(files).some(key => key !== stylePath && basename(key) === basename(stylePath))
  views[stylePath] = ambiguous ? null : files[stylePath] && Uint8Array.from(files[stylePath])
  return Object.seal(views)
}

export const notationBits = Object.freeze({ standard: 1, tab: 2, slash: 4, numbered: 8 })
const { standard, tab, slash, numbered } = notationBits
const mask = standard | tab | slash | numbered

export function notationFlags(staff) {
  return (staff.showStandardNotation ? standard : 0) | (staff.showTablature ? tab : 0)
    | (staff.showSlash ? slash : 0) | (staff.showNumbered ? numbered : 0)
}

export function allowedNotation(track) {
  if (track.staves.some(staff => staff.isPercussion)) return standard | slash
  return track.staves.every(staff => staff.isStringed) ? mask : standard | slash | numbered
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

function readViews(views, count) {
  if (!views) unsupported()
  const part = views[partPath], layout = views[layoutPath]
  if (!part && !layout) return null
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
  if (layout && layout.byteLength < visibilityAt + count * (singles ? 2 : 1)) unsupported()
  return { part, layout, singles }
}

export function arrangeTrackViews(views, count, order) {
  const parsed = readViews(views, count)
  if (!parsed) return
  const { part, layout, singles } = parsed
  const next = remap(part, flagsAt, count, order, singles ? singleSize : 0, false)
  const updated = new DataView(next.buffer)
  if (singles) updated.setUint32(0, order.length + 1)
  updated.setUint32(groupCountAt, order.length)
  if (layout) views[layoutPath] = remap(layout, visibilityAt, count, order, singles ? 1 : 0, true)
  views[partPath] = next
}

// With neither view file present, write only PartConfiguration in the GP7
// layout. The score's existing visibility still comes from the original file.
function newParts({ tracks, stylesheet }) {
  const first = flagsAt + tracks.length
  const end = first + tracks.length * singleSize
  const part = new Uint8Array(end + countSize)
  const data = new DataView(part.buffer)
  data.setUint32(0, tracks.length + 1)
  part[countSize] = stylesheet.multiTrackMultiBarRest ? 1 : 0
  data.setUint32(groupCountAt, tracks.length)
  for (const [i, track] of tracks.entries()) {
    if (!track.staves.length) unsupported()
    const offset = first + i * singleSize
    part[offset] = stylesheet.perTrackMultiBarRest?.has(i) ? 1 : 0
    data.setUint32(offset + 1, 1)
    const flags = notationFlags(track.staves[0])
    part[flagsAt + i] = flags
    part[offset + singleSize - 1] = flags
  }
  data.setUint32(end, 1)
  return part
}

function checkStaffViews(tracks, reopened, selected, flags) {
  for (const [i, source] of tracks.entries()) {
    const actual = reopened.tracks[i]
    if (actual?.staves.length !== source.staves.length
      || actual.isVisibleOnMultiTrack !== source.isVisibleOnMultiTrack
      || actual.staves.some((staff, j) => notationFlags(staff) !== (i === selected ? flags : notationFlags(source.staves[j]))))
      throw new Error('다시 연 GP에서 보표 표시 설정이 달라져 변경을 취소했습니다.')
  }
}

export function groupedRests(score, target) {
  const style = score.stylesheet
  return target === 'ensemble' ? style.multiTrackMultiBarRest === true : style.perTrackMultiBarRest?.has(target) === true
}

// PartConfiguration stores this flag before each view's group count, not
// in the byte that controls the staff notation. Preserve the opaque tail.
export function setGroupedRests(target, on) {
  return (_tree, score, views) => {
    const { tracks } = score
    const ensemble = target === 'ensemble'
    if (typeof on !== 'boolean' || !ensemble && (!Number.isInteger(target) || !tracks[target]))
      throw new Error('여러 마디 쉼표를 바꿀 총보나 파트보를 선택하세요.')
    const { part, singles } = readViews(views, tracks.length) ?? { part: newParts(score), singles: true }
    if (!ensemble && !singles) throw new Error('이 파일에는 별도 파트보가 없어 총보의 쉼표만 바꿀 수 있습니다.')
    part[ensemble ? countSize : flagsAt + tracks.length + target * singleSize] = on ? 1 : 0
    views[partPath] = part
    return ({ score: next }) => {
      checkStaffViews(tracks, next)
      for (const id of ['ensemble', ...tracks.keys()]) {
        const expected = target === id ? on : groupedRests(score, id)
        if (groupedRests(next, id) !== expected)
          throw new Error('다시 연 GP의 여러 마디 쉼표 설정이 달라 변경을 취소했습니다.')
      }
    }
  }
}

export function writeNotation(views, score, index, flags) {
  const { tracks } = score
  if (!Number.isInteger(index) || !tracks[index]) throw new Error('표기를 바꿀 트랙을 선택하세요.')
  if (!Number.isInteger(flags) || flags < 1 || flags > mask || (flags & ~allowedNotation(tracks[index])))
    throw new Error('이 악기에 맞는 표기를 하나 이상 선택하세요.')
  const { part, singles } = readViews(views, tracks.length) ?? { part: newParts(score), singles: true }
  function replace(at) {
    part[at] = (part[at] & ~mask) | flags
  }
  replace(flagsAt + index)
  if (singles) replace(flagsAt + tracks.length + (index + 1) * singleSize - 1)
  views[partPath] = part

  // alphaTab applies the full score's one byte per track to every staff.
  // Check the rest of the score too, including tracks inferred in a bare GP.
  return reopened => checkStaffViews(tracks, reopened, index, flags)
}
