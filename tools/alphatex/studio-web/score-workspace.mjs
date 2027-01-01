import { scoreFretboard } from './score-fingering.mjs'
import { selectionBar } from './proposal-audition.mjs'
import { scorePages } from './score-bars.mjs'
import { scoreSurface } from './score-surface.mjs'
import { scoreTools } from './score-tools.mjs'
import { scoreEditBar } from './score-edit-bar.mjs'
import { compositionPanel } from './composition-panel.mjs'
import { scalePractice } from './scale-practice.mjs'
import { activeKeys } from './score-numbered.mjs'
import { scoreCoach } from './score-coach.mjs'
import { keyOnward } from './section-keys.mjs'
import { updateControl, writeLabel } from './studio-labels.mjs'

// Keep the playback cursor moving without re-engraving the score on each
// player tick. A range selected for an edit or a question stays selected.
const pageBars = 12
const emptySections = []

// The row above the score takes more lines on a narrow screen once something is
// picked. Scrolling by what it gains or loses leaves the note under the pointer.
function holdBelow(row) {
  const view = row.closest('[data-el=document]')
  let height = row.offsetHeight
  const observer = new ResizeObserver(() => {
    const next = row.offsetHeight
    if (height && next) view.scrollTop += next - height
    height = next
  })
  observer.observe(row)
  return () => observer.disconnect()
}

export function scoreWorkspace(ui, bridge, actions) {
  const coach = scoreCoach(ui.coach, {
    ...bridge, access: bridge.keeperAccess, arrange: actions.arrange,
    saveScore: actions.saveScore, returnToEditor: actions.returnToEditor,
    manageAccess: bridge.keeperAccess?.set && (() => {
      if (ui.keeperMenu.hidden) return
      ui.keeperMenu.open = true
      ui.keeperMenu.querySelector('input')?.focus()
    }),
    revision: (id, signal) => bridge.command({ op: 'revision', id }, signal),
  })
  const surface = scoreSurface(ui.paper, actions, ui.properties)
  function ask() {
    if (current?.view === 'score' && (surface.dragging() || !surface.finishNumber())) return
    if (!coach.open()) actions.message('곡에 있는 마디를 고른 뒤 질문을 작성하세요.')
  }
  const tools = scoreTools(ui.scoreTools, actions), editBar = scoreEditBar(ui.editTools, { ...actions, ask })
  const releaseBelow = holdBelow(ui.editRow)
  const compose = compositionPanel(ui.composition, {
    selectMeasure({ startTick }) { actions.pickAt({ ids: [], startTick, tick: startTick }) },
    listenScale: actions.listenScale,
    preview: actions.preview, insert: actions.insert, setSection: actions.setSection, message: actions.message,
    transition: actions.transition, compareHere: actions.compareHere, compareThere: actions.compareThere, stopSample: actions.stopSample,
    list: signal => bridge.command({ op: 'list' }, signal),
    open: (id, signal) => bridge.command({ op: 'open', id }, signal),
    ask: bridge.arrangements?.question && bridge.keeperAccess ? coach.ask : undefined,
  })
  const scales = scalePractice(ui.scalePractice, { createPlayer: bridge.createPlayer, ...actions.practice })
  let current, timing, pages, sounding
  // The bar that the cursor opens past the end is already in the key of the end.
  let drawn = {}
  function drawnSections() {
    const { sections, songEnd, horizon } = current
    if (drawn.sections !== sections || drawn.songEnd !== songEnd || drawn.horizon !== horizon)
      drawn = { sections, songEnd, horizon, onward: keyOnward(sections, songEnd, horizon) }
    return drawn.onward
  }
  function drawScore() {
    const { horizon, song } = current
    if (!timing || timing.bars !== song.bars || timing.meters !== song.meters ||
        timing.ppq !== song.ppq || timing.horizon !== horizon) {
      timing = { bars: song.bars, meters: song.meters, ppq: song.ppq, horizon }
      pages = scorePages(song, horizon, pageBars)
    }
    updateControl(ui.unavailable, { hidden: !!pages && !pages.incomplete })
    if (!ui.unavailable.hidden) writeLabel(ui.unavailable, pages
      ? '일부 마디선이 MIDI 틱 사이에 있어 해당 마디는 표시하지 않았습니다. 피아노 롤에서 확인하세요.'
      : '이 곡의 마디 경계를 표시할 수 없습니다. 피아노 롤에서 편집하세요.')
    updateControl(ui.paper, { hidden: !pages })
    if (pages) surface.draw({ ...current, sections: drawnSections(), pages })
  }
  function hideScore() {
    updateControl(ui.paper, { hidden: true })
    updateControl(ui.unavailable, { hidden: true })
  }
  function harmony(range, tick, playing) {
    if (!range) return compose.update(null, current.song.id)
    const { song, horizon } = current
    const nextBar = range.endTick < horizon ? selectionBar(song, range.endTick, horizon) : null
    // Following playback changes what is being inspected. An edit or a
    // question must never target a different range behind the moving view.
    const follows = playing && (range.startTick !== current.range?.startTick || range.endTick !== current.range?.endTick)
    compose.update({ ...current, editRange: current.range ?? range, range, tick, nextBar, busy: current.busy || follows,
      ...(playing && { entry: null, picked: new Set() }) })
  }
  function draw(state) {
    // An empty measure opened after the song is not in its saved revision.
    const beyond = state?.range && state.range.endTick > state.songEnd
    coach.update(beyond ? { ...state, range: undefined } : state ?? {})
    sounding = undefined
    if (!state?.track) {
      current = null
      hideScore()
      tools(null)
      editBar.draw(null)
      compose.update(null)
      scales.update(null)
      return
    }
    const { track, song, tick, view, playing } = state
    const { sheet } = song
    const canSetSection = !song.id.startsWith('native-') && (song.kind !== 'cubase' || state.isPart)
    const canStructure = canSetSection && ['phrase', 'midi', 'dawproject'].includes(song.kind)
    const fretboard = scoreFretboard(sheet, track, current?.fretboard)
    current = { ...state, canAsk: coach.canOpen(), canSetSection, canStructure, fretboard, instrument: fretboard.instrument,
      sections: sheet?.sections ?? emptySections, values: [...ui.snap.options] }
    tools(current)
    editBar.draw(current)
    const key = activeKeys(song, current.sections).findLast(row => row.tick <= (state.range?.startTick ?? tick))
    scales.update({ ...current, key: key && (key.fromFile || current.sections.includes(key.key)) ? key.key : null })
    if (view === 'score') drawScore()
    else hideScore()
    if (playing) position(tick, true)
    else harmony(state.range, tick, false)
  }
  function position(tick, follow) {
    if (!current) return
    if (current.view === 'score' && pages) surface.position(tick, follow)
    if (!follow || !current.playing || surface.dragging()) return
    if (sounding && sounding.startTick <= tick && tick < sounding.endTick) return compose.position(tick)
    sounding = selectionBar(current.song, tick, current.horizon)
    if (sounding) harmony({ ...sounding, firstBar: sounding.bar, lastBar: sounding.bar }, tick, true)
  }
  return { draw, position, ask, seen: surface.seen, show: surface.show, stringOf: surface.stringOf, keepTyped: surface.keepTyped, openScales: scales.open, stopScales: scales.stop, openMeter: editBar.openMeter,
    destroy() { releaseBelow(); scales.close(); compose.destroy(); coach.destroy(); surface.destroy() } }
}
