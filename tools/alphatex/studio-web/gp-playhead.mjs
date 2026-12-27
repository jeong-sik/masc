// Renderer bounds can be from a transposed display copy. Match by written
// position, then use alphaTab's performed ticks for swing, pickups and jumps.
function key(beat) {
  const { voice } = beat, { bar } = voice, { staff } = bar
  return [staff.track.index, staff.index, bar.index, voice.index, beat.index].join('/')
}

export function beatPositions(bounds) {
  const boxes = new Map()
  for (const { beat, onNotesX } of bounds) {
    if (Number.isFinite(onNotesX) && !boxes.has(key(beat))) boxes.set(key(beat), onNotesX)
  }
  let previous, track, found, visible
  return (mode, box, bar, focus, tick, lookup) => {
    if (!lookup || !box || !Number.isFinite(tick) || mode === 'none' || mode === 'bar') return
    if (lookup !== previous || track !== focus) {
      previous = lookup
      track = focus
      visible = new Set([focus])
      found = null
    }
    const time = tick - lookup.shift
    found = lookup.table.findBeat(visible, time, found)
    if (!found || found.beat.voice.bar.index !== bar) return
    const x = boxes.get(key(found.beat))
    if (x === undefined) return
    let left = x
    if (mode === 'smooth' && found.end > found.start) {
      const next = found.nextBeat?.beat
      const to = next && next.voice.bar.index === bar ? boxes.get(key(next)) : undefined
      const until = to !== undefined && to > x ? to : box.x + box.w
      const fraction = Math.max(0, Math.min(1, (time - found.start) / (found.end - found.start)))
      left += fraction * (until - x)
    }
    return { x: left - 1, y: box.y, w: 2, h: box.h }
  }
}
