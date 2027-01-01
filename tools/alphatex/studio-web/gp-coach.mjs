import { ticksPerQuarter } from '../score-performance.mjs'
import { beatIn, beatSpan, fromPlayedBeats, isBeatRange, passageName, selectionKey } from './gp-beat-selection.mjs'
import { selectedBars, playedSelection } from './gp-selection.mjs'
import { keeperAccessPanel } from './keeper-access.mjs'
import { scoreCoach } from './score-coach.mjs'

// The archive generates its lookup from a fresh GP reader. Compare the
// saved visits and the printed endpoints before trusting its performed ticks.
function selectedBeats(project, score, pos, performance, first, last) {
  if (![pos.anchorBeat, pos.beat, pos.staff, pos.voice].every(n => Number.isSafeInteger(n) && n >= 0) ||
      !score.tracks[pos.track].staves?.[pos.staff]) throw new Error('질문할 보표와 구간의 양 끝 박을 확인하세요.')
  const played = performance?.()
  const visits = played?.lookup?.table?.masterBars
  const mismatch = () => new Error('선택한 박의 연주 시각과 저장본이 다릅니다. 악보를 다시 확인하세요.')
  if (project.ppq !== ticksPerQuarter || !Array.isArray(played?.bars) || played.bars.length !== project.bars.length ||
      visits?.length !== project.bars.length || project.bars.some(({ index, tick, end }, i) => {
        const bar = played.bars[i], visit = visits[i]
        return !bar || bar.index !== index || bar.tick !== tick || bar.end !== end ||
          visit?.masterBar?.index !== index || Math.round(visit.end + played.lookup.shift) !== end ||
          (i ? Math.round(visit.start + played.lookup.shift) : 0) !== tick
      })) throw mismatch()

  const { start, end } = beatSpan(pos)
  for (const [where, visit] of [[start, first], [end, last]]) {
    const master = visits[visit].masterBar
    const printed = beatIn(score, where)
    const performed = beatIn(master.score, where)
    if (!printed || !performed || master.index !== where.bar ||
        master.tripletFeel !== score.masterBars[where.bar].tripletFeel ||
        printed.displayStart !== performed.displayStart || printed.displayDuration !== performed.displayDuration ||
        printed.graceType !== performed.graceType) throw mismatch()
  }
  const ticks = fromPlayedBeats(played, pos)
  // A grace can sound before the downbeat. Do not broaden an ordinary beat
  // into the preceding measure when the lookup is inconsistent.
  if (ticks.startTick < project.bars[first].tick && !beatIn(score, start).graceType) throw mismatch()
  const label = '보표 ' + (pos.staff + 1) + ' · 성부 ' + (pos.voice + 1) + ' · ' + passageName(pos)
  return { ticks, selection: { label, key: selectionKey(pos) } }
}

// Use the same first pass as GP loop playback. A jump can reach the end
// while skipping written measures. A question must cover every selected bar.
function firstPass(project, score, pos, performance) {
  const { first, last } = selectedBars(pos)
  if (!Number.isSafeInteger(pos.bar) || pos.anchor !== undefined && !Number.isSafeInteger(pos.anchor) ||
      first < 0 || last >= score.masterBars.length)
    throw new Error('악보에서 질문할 마디를 선택하세요.')
  const { bars } = project
  const { startTick, endTick } = playedSelection({ first, last }, bars)
  const from = bars.findIndex(row => row.tick === startTick)
  const covered = new Set()
  let tick = startTick, until = from
  for (; until < bars.length && tick < endTick; until++) {
    const row = bars[until]
    if (row.tick !== tick || !Number.isSafeInteger(row.end) || row.end <= tick ||
        !Number.isSafeInteger(row.index) || row.index < first || row.index > last) break
    covered.add(row.index)
    tick = row.end
  }
  if (!Number.isSafeInteger(startTick) || startTick < 0 || tick !== endTick || covered.size !== last - first + 1 ||
      from > 0 && bars[from - 1].end !== startTick || until < bars.length && bars[until].tick !== endTick)
    throw new Error('첫 연주에서 이어지지 않는 마디가 있습니다. 구간을 나눠 선택하세요.')
  const passage = until === from + 1 ? String(until) : (from + 1) + '–' + until
  const range = { firstBar: first + 1, lastBar: last + 1, startTick, endTick }
  if (!isBeatRange(pos)) return { range, passage }
  const { ticks, selection } = selectedBeats(project, score, pos, performance, from, until - 1)
  return { range: { ...range, ...ticks }, passage, selection }
}

function savedPassage({ project, current, pos, dirty, performance }) {
  if (!project || dirty) return { reason: 'Keeper에게 물으려면 현재 기보를 GP 사본으로 저장하세요.' }
  if (project.kind !== 'gp' || !project.id || !project.revision || !Array.isArray(project.bars) ||
      !Array.isArray(project.tracks) || project.parts !== undefined && !Array.isArray(project.parts))
    return { reason: '저장된 GP 악보와 연주 순서를 확인할 수 없습니다.' }
  const score = current.score
  // The Studio track list follows MIDI events. It need not be in staff order.
  const written = score.tracks[pos.track]
  const matches = project.tracks.filter(track => track?.index === pos.track)
  if (!written || written.index !== pos.track || matches.length !== 1 || typeof matches[0].id !== 'string' || !matches[0].id)
    return { reason: '저장된 악보에서 이 트랙을 찾을 수 없습니다.' }
  // music_read_notes resolves an added part before a file track.
  const track = matches[0]
  if (project.parts?.some(part => part?.id === track.id) ||
      project.tracks.some(other => other !== track && other?.id === track.id))
    return { reason: '저장본에 같은 ID를 쓰는 트랙이 있어 질문할 대상을 구분할 수 없습니다.' }
  try {
    return { song: project, track, ...firstPass(project, score, pos, performance) }
  } catch (error) { return { reason: error.message } }
}

export function writtenCoach(host, bridge) {
  const info = document.createElement('p')
  info.dataset.gp = 'coachInfo'
  info.tabIndex = -1
  const panel = document.createElement('details')
  panel.dataset.gp = 'coach'
  panel.className = 'ms-score-coach'
  panel.hidden = true
  const menu = document.createElement('details')
  menu.dataset.gp = 'coachAccess'
  menu.className = 'ms-keeper'
  menu.hidden = true
  host.append(info, panel, menu)

  let disposed = false, last
  const active = () => !disposed && bridge.active()
  const access = bridge.keeperAccess
  const selectAccess = access?.list && access.set && keeperAccessPanel(menu, access, active).select
  const coach = scoreCoach(panel, {
    active, access, arrangements: bridge.arrangements,
    revision: (id, signal) => bridge.command({ op: 'revision', id }, signal),
  })

  function update(state) {
    if (!active()) return
    const { project, busy, visible = true } = state
    const target = visible ? savedPassage(state) : {}
    // A copy is a separate project even when its initial document hashes
    // to the same revision. Its grants and conversation start separately.
    if (project?.id !== last?.song.id || project?.revision !== last?.song.revision) last = undefined
    selectAccess?.(target.song && !busy ? project : undefined)
    if (!visible || !target.song) {
      // Suspend a draft on the same saved project through an edit and undo.
      // Never address a changed track by its old position.
      coach.update({ ...last, dirty: true, busy: true, visible: false })
      info.textContent = visible ? target.reason : ''
      return
    }
    last = target
    info.textContent = project.title + ' · 첫 연주는 재생 순서로 ' + target.passage + '마디입니다. ' +
      '선택한 시간에 같은 트랙의 다른 보표와 성부, 앞에서 이어진 음도 읽습니다.'
    coach.update({ ...target, dirty: false, busy })
  }
  function ask(text) {
    if (!active()) return
    if (panel.hidden) info.focus()
    else coach.ask(text)
  }
  function destroy() {
    disposed = true
    coach.destroy()
    selectAccess?.(undefined)
    host.replaceChildren()
  }
  return { update, ask, destroy }
}
