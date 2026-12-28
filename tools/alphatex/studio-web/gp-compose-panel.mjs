import { compositionPanel } from './composition-panel.mjs'
import { compositionAudition, passageMidi } from './composition-audition.mjs'
import { pitchName } from './piano-roll.mjs'
import { writtenCoach } from './gp-coach.mjs'
import { writtenMusic } from './gp-composition.mjs'
import { passagePattern, passagePerformance, writtenNote, writtenPassage, writtenScale, writtenTransition } from './gp-composition-audition.mjs'
import { fromPlayedBeats } from './gp-beat-selection.mjs'
import { selectedBars } from './gp-selection.mjs'
import { harmonySpans, mixedBars } from './gp-harmony.mjs'
import { harmonyOf } from './gp-harmony-edit.mjs'

export function compositionTools(host, { bridge, zip, archive, active, apply, select, setHarmony, pause, report, fail }) {
  const heading = document.createElement('p')
  heading.dataset.gp = 'harmonyInfo'
  const holder = document.createElement('div')
  const invited = document.createElement('div')
  host.append(heading, holder, invited)
  const connected = bridge.arrangements?.question && bridge.keeperAccess?.list
  const coach = connected ? writtenCoach(invited, { ...bridge, active }) : null
  const samples = compositionAudition(bridge, {
    pause, failed: fail,
    status(text, before) { report(text, false, before) },
  })
  const localId = crypto.randomUUID()
  let current, music, state, pos, open = false

  // Capture the revision now. A slow player can request its bytes later,
  // when a different location or a different GP revision is on screen.
  function listen(make, label) {
    const source = current
    const selection = pos
    samples.listen(async () => {
      if (!active() || !open || source !== archive.current || pos !== selection)
        throw new Error('악보가 바뀌었습니다. 다시 재생하세요.')
      return make()
    }, label)
  }
  const panel = compositionPanel(holder, {
    selectMeasure({ bar }) {
      const index = bar - 1
      const staff = current.score.tracks[pos.track].staves[pos.staff]
      const voice = staff.bars[index].voices[pos.voice]
      const beat = voice?.beats.find(item => !item.graceType)?.index ?? 0
      select({ unit: 'bars', bar: index, anchor: index, beat, note: 0 })
    },
    listenScale(pitches) {
      const snapshot = state
      listen(() => writtenScale(current, pos, pitches, snapshot, archive), '음계 듣는 중')
    },
    preview(note) {
      listen(() => writtenNote(current, pos, note, state, archive), pitchName(note.pitch) + ' 미리 듣는 중')
    },
    insert(note, options) {
      try {
        const plan = music.insert(pos, note, options)
        const accepted = apply(plan.change, plan.move)
        if (accepted && plan.atEnd) report('마지막 박에 입력했습니다. 이어 쓰려면 박이나 마디를 추가하세요.')
      } catch (error) { fail(error) }
    },
    setSection: choice => setHarmony(selectedBars(pos), choice),
    transition(note) {
      listen(() => writtenTransition(current, pos, music.insert(pos, note), { engine: bridge.notationEngine, zip }),
        '앞 마디와 ' + pitchName(note.pitch) + ' 이어 듣는 중')
    },
    compareHere: () => listen(() => writtenPassage(archive, pos), 'A · 선택한 트랙의 첫 연주'),
    comparisonSource(selection) {
      if (selection !== state || current !== archive.current) throw new Error('비교할 구간을 다시 고르세요.')
      const range = fromPlayedBeats(passagePerformance(archive, pos), pos)
      const { timing, notes } = passagePattern(archive, pos)
      const played = notes.filter(note => note.track === pos.track)
        .map(({ start, duration, pitch, channel }) => ({ tick: start, duration, pitch, channel }))
      return { song: { id: selection.song.id, ppq: timing.ppq }, range, track: { ...selection.track, notes: played } }
    },
    compareThere(reference, { firstTick, lastTick, endTick, trackId }) {
      listen(() => passageMidi(reference, reference, { startTick: firstTick, lastAttackTick: lastTick, endTick }, [trackId]),
        'B · ' + reference.title + '의 비슷한 구간')
    },
    list: signal => bridge.command({ op: 'list' }, signal),
    open: (id, signal) => bridge.command({ op: 'open', id }, signal),
    ask: coach?.ask, stopSample: samples.stop,
  })

  function update({ position, project, busy, visible }) {
    const changed = current !== archive.current
    const sourceId = project?.id ?? localId
    if (changed || pos !== position) samples.stop()
    pos = position
    coach?.update({ visible, project, current: archive.current, pos, busy, dirty: archive.dirty,
      performance: () => passagePerformance(archive, position) })
    if (!visible) {
      const switched = state && state.song.id !== sourceId
      if (open || switched) {
        samples.stop()
        panel.update(null, sourceId)
        if (switched) state = undefined
      }
      open = false
      return
    }
    if (!open) panel.expand()
    open = true
    try {
      if (changed) {
        music = writtenMusic(archive.current)
        current = archive.current
      }
      const choices = harmonyOf(current.tree)
      const mixed = mixedBars(choices)
      const span = selectedBars(pos)
      const sections = harmonySpans(choices, music.bars)
      const selection = music.state(pos, sections)
      state = { ...selection, busy, song: { ...selection.song, id: sourceId },
        mixedSelection: mixed.some(bar => bar > span.first && bar <= span.last + 1) }
      panel.update(state)
      const percussion = current.score.tracks[pos.track].staves[pos.staff].isPercussion
      heading.classList.toggle('is-error', mixed.length > 0)
      heading.textContent = mixed.length ? mixed.join(', ') + '마디의 음계 설정이 다릅니다. 마디를 골라 지정하거나 해제하세요.'
        : percussion ? '음계와 지판은 음높이가 있는 보표에서 열립니다.'
          : '음계와 코드는 Studio 사본에 저장됩니다. 내려받은 GP에는 포함되지 않습니다.'
    } catch (error) {
      panel.update(null, sourceId)
      heading.classList.add('is-error')
      heading.textContent = error.message
    }
  }
  return {
    update, stop() { panel.closeMeasures(); samples.stop() },
    destroy() { open = false; panel.destroy(); coach?.destroy(); samples.close() },
  }
}
