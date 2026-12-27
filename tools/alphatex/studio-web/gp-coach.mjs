import { selectedBars, playedSelection } from './gp-selection.mjs'
import { keeperAccessPanel } from './keeper-access.mjs'
import { scoreCoach } from './score-coach.mjs'

// Use the same first pass as GP loop playback. A jump can reach the end
// while skipping written measures. A question must cover every selected bar.
function firstPass(project, score, pos) {
  const { first, last } = selectedBars(pos)
  if (!Number.isSafeInteger(first) || !Number.isSafeInteger(last) || first < 0 || last >= score.masterBars.length)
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
  return { range: { firstBar: first + 1, lastBar: last + 1, startTick, endTick }, passage }
}

function savedPassage({ project, current, pos, dirty }) {
  if (!project || dirty) return { reason: 'Keeper에게 물으려면 현재 기보를 GP 사본으로 저장하세요.' }
  if (project.kind !== 'gp' || !project.id || !project.revision || !Array.isArray(project.bars) || !Array.isArray(project.tracks))
    return { reason: '저장된 GP 악보와 연주 순서를 확인할 수 없습니다.' }
  const score = current.score
  // The Studio track list follows MIDI events. It need not be in staff order.
  const written = score.tracks[pos.track]
  const matches = project.tracks.filter(track => track.index === pos.track)
  if (!written || written.index !== pos.track || matches.length !== 1 || !matches[0].id)
    return { reason: '저장된 악보에서 이 트랙을 찾을 수 없습니다.' }
  try {
    const { range, passage } = firstPass(project, score, pos)
    return { song: project, track: matches[0], range, passage }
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
  const selectAccess = access?.list && access.set && keeperAccessPanel(menu, access, active)
  const coach = scoreCoach(panel, {
    active, access, arrangements: bridge.arrangements,
    revision: (id, signal) => bridge.command({ op: 'revision', id }, signal),
  })

  function update(state) {
    if (!active()) return
    const { project, busy } = state
    const target = savedPassage(state)
    // A copy is a separate project even when its initial document hashes
    // to the same revision. Its grants and conversation start separately.
    if (project?.id !== last?.song.id || project?.revision !== last?.song.revision) last = undefined
    selectAccess?.(target.song && !busy ? project : undefined)
    if (!target.song) {
      // Suspend a draft on the same saved project through an edit and undo.
      // Never address a changed track by its old position.
      coach.update({ ...last, dirty: true, busy: true })
      panel.hidden = true
      info.textContent = target.reason
      return
    }
    last = target
    info.textContent = project.title + ' · 처음 연주하는 구간은 재생 순서로 ' + target.passage + '마디입니다.'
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
