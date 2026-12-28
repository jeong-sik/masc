import { groupedRests } from './gp-track-views.mjs'

export function groupsEnabled(score, tracks) {
  return groupedRests(score, tracks.length === 1 ? tracks[0] : 'ensemble')
}

// Only call this with a display or print copy. The saved flags belong to
// the source score and must survive changing views.
export function expandRestGroups(copy) {
  copy.stylesheet.multiTrackMultiBarRest = false
  copy.stylesheet.perTrackMultiBarRest = new Set()
}

// A rest can still be performing a previous measure, carrying a chord or
// showing a cue. alphaTab's rest-only test doesn't inspect those details.
export function hasRestCues(tracks, start, end) {
  for (const track of tracks) for (const staff of track.staves) {
    for (let i = start; i < end; i++) {
      const bar = staff.bars[i]
      if (!bar.isRestOnly) continue
      if (bar.simileMark || bar.voices.some(voice => voice.beats.some(beat =>
        beat.text || beat.chordId || beat.showTimer || beat.lyrics?.some(Boolean)))) return true
    }
  }
  return false
}

// The public renderer returns one box for a rest run, indexed by the
// first measure. Fill only skipped columns that are silent on every part
// in this view. Never treat a missing attack as a rest.
export function restGeometry(bars, score, tracks) {
  const groups = []
  const staves = tracks.flatMap(i => score.tracks[i].staves)
  const count = score.masterBars.length
  for (let start = 0; start < count; start++) {
    const box = bars.get(start)
    if (!box || !(box.w > 0)) continue
    let end = start + 1
    while (end < count && !bars.has(end)) end++
    const length = end - start
    if (length < 2) continue
    for (let i = start; i < end; i++) {
      if (staves.some(staff => !staff.bars[i].isRestOnly))
        throw new Error((i + 1) + '마디의 연주 위치를 확인할 수 없습니다. 여러 마디 쉼표를 펼치세요.')
    }
    const { x, y, w, h } = box
    groups.push({ start, length, x, y, w, h })
    for (let i = 0; i < length; i++)
      bars.set(start + i, { x: x + i * w / length, y, w: w / length, h, grouped: true })
    start = end - 1
  }
  return groups
}

export function restHit(groups, x, y, position) {
  for (const box of groups) {
    if (x < box.x || x >= box.x + box.w || y < box.y || y >= box.y + box.h) continue
    const bar = box.start + Math.floor((x - box.x) * box.length / box.w)
    const { track, staff, voice } = position
    return { track, staff, voice, bar, beat: 0, note: 0 }
  }
}
