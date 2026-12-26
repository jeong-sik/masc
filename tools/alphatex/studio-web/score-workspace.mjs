import { scoreFretboard } from './score-fingering.mjs'
import { selectionBar } from './proposal-audition.mjs'
import { pageOf } from './score-bars.mjs'
import { scoreSurface } from './score-surface.mjs'
import { scoreTools } from './score-tools.mjs'
import { compositionPanel } from './composition-panel.mjs'
import { scoreCoach } from './score-coach.mjs'

// Keep the playback cursor moving without re-engraving the score on each
// player tick. A range selected for an edit or a question stays selected.
const pageBars = 12

export function scoreWorkspace(ui, bridge, actions) {
  const surface = scoreSurface(ui.paper, actions)
  const tools = scoreTools(ui.scoreTools, actions)
  const coach = scoreCoach(ui.coach, {
    ...bridge, access: bridge.keeperAccess, arrange: actions.arrange,
    revision: (id, signal) => bridge.command({ op: 'revision', id }, signal),
  })
  const compose = compositionPanel(ui.composition, {
    preview: actions.preview, insert: actions.insert, setSection: actions.setSection, message: actions.message,
    transition: actions.transition, compareHere: actions.compareHere, compareThere: actions.compareThere, stopSample: actions.stopSample,
    list: signal => bridge.command({ op: 'list' }, signal),
    open: (id, signal) => bridge.command({ op: 'open', id }, signal),
    ask: bridge.arrangements?.question && bridge.keeperAccess ? coach.ask : undefined,
  })
  let current, bars = [], sounding
  function drawPage(at) {
    const { horizon, song } = current
    bars = pageOf(song, at, horizon, pageBars)
    ui.unavailable.hidden = !!bars.length
    ui.paper.hidden = !bars.length
    if (bars.length) surface.draw({ ...current, bars })
  }
  function harmony(range, tick, playing) {
    if (!range) return compose.update(null)
    const { song, horizon } = current
    const nextBar = range.endTick < horizon ? selectionBar(song, range.endTick, horizon) : null
    // Following playback changes what is being inspected. An edit or a
    // question must never target a different range behind the moving view.
    const follows = playing && (range.startTick !== current.range?.startTick || range.endTick !== current.range?.endTick)
    compose.update({ ...current, editRange: current.range ?? range, range, tick, nextBar, busy: current.busy || follows,
      ...(playing && { entry: null, picked: new Set() }) })
  }
  function draw(state) {
    coach.update(state ?? {})
    sounding = undefined
    if (!state?.track) {
      current = null
      ui.paper.hidden = ui.unavailable.hidden = true
      tools(null)
      compose.update(null)
      return
    }
    const { track, song, entry, tick, view, playing } = state
    const { sheet } = song
    const canSetSection = !song.id.startsWith('native-') && (song.kind !== 'cubase' || state.isPart)
    const canStructure = canSetSection && ['phrase', 'midi', 'dawproject'].includes(song.kind)
    const fretboard = scoreFretboard(sheet, track, current?.fretboard)
    current = { ...state, canSetSection, canStructure, fretboard, instrument: fretboard.instrument,
      sections: sheet?.sections ?? [], values: [...ui.snap.options] }
    tools(current)
    ui.paper.hidden = view !== 'score'
    ui.unavailable.hidden = true
    if (view === 'score') {
      const id = [...state.picked].at(-1)
      const lead = id === undefined ? null : track.notes.find(n => n.id === id)
      drawPage(playing ? tick : entry?.tick ?? lead?.tick ?? tick)
    }
    if (playing) position(tick, true)
    else harmony(state.range, tick, false)
  }
  function position(tick, follow) {
    if (!current) return
    if (current.view === 'score' && bars.length) {
      if (follow && !surface.dragging() && tick < current.horizon &&
          (tick < bars[0].startTick || tick >= bars.at(-1).endTick)) drawPage(tick)
      surface.position(tick, follow)
    }
    if (!follow || !current.playing || surface.dragging()) return
    if (sounding && sounding.startTick <= tick && tick < sounding.endTick) return compose.position(tick)
    sounding = selectionBar(current.song, tick, current.horizon)
    if (sounding) harmony({ ...sounding, firstBar: sounding.bar, lastBar: sounding.bar }, tick, true)
  }
  return { draw, position, stringOf: surface.stringOf, destroy() { compose.destroy(); coach.destroy(); surface.destroy() } }
}
