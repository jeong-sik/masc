import { backingTrack } from './backing-track.mjs'
import { recordedMeasures } from './gp-backing-time.mjs'
import { performedBeat } from './gp-beat-selection.mjs'

// The GP window can have unsaved changes and a different playback order
// from the Studio project. Its recording belongs only to this editor.
export function scoreBacking(pane, { engine, zip, archive, rehearsal, position, name, report }) {
  let current, clock
  function state() {
    if (clock?.owner !== archive.current) {
      const owner = archive.current
      const { bars, lookup } = rehearsal.prepare(undefined, { backing: true })
      const song = { bars, title: name() }
      clock = { owner, song, lookup, timing: { bars }, maxTick: bars.at(-1).end,
        measures: recordedMeasures(owner.measureKeys, bars) }
    }
    const { bars } = clock.song, { lookup } = clock, live = rehearsal.tick
    if (live != null) return { ...clock, tick: live }
    const pos = position(), visit = bars.findIndex(bar => bar.index === pos.bar)
    // Looking up the selected beat can fail for an empty voice. Resolve
    // it only when requested so a valid recording keeps playing.
    return { ...clock, tick: bars[visit]?.tick, get cursorTick() {
      return performedBeat({ bars, lookup }, pos, visit).startTick
    } }
  }
  const track = backingTrack({}, {
    pane, player: rehearsal, state, fail: problem => report(problem.message, true),
    archive: () => ({ engine, zip, source: archive.current.bytes }),
    adjust() {
      try { rehearsal.change() }
      catch (error) { rehearsal.stop(); report(error.message, true) }
    },
  })
  return {
    update(next) {
      if (current === next) return
      current = next
      clock = null
      track.source(next.score)
      track.position()
    },
    position: track.position,
    mix: track.mix,
    destroy: track.destroy,
  }
}
