import { backingTrack } from './backing-track.mjs'
import { recordedMeasures } from './gp-backing-time.mjs'

// The GP window can have unsaved changes and a different playback order
// from the Studio project. Its recording belongs only to this editor.
export function scoreBacking(pane, { engine, zip, archive, rehearsal, position, name, report }) {
  let current, clock
  function state() {
    if (clock?.owner !== archive.current) {
      const owner = archive.current
      const { bars } = rehearsal.prepare(undefined, { backing: true })
      const song = { bars, title: name() }
      clock = { owner, song, timing: { bars }, maxTick: bars.at(-1).end,
        measures: recordedMeasures(owner.measureKeys, bars) }
    }
    const tick = rehearsal.tick ?? clock.song.bars.find(bar => bar.index === position().bar)?.tick
    return { ...clock, tick }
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
