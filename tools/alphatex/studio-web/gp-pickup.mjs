import { gpifOffset } from '../score-mix.mjs'
import { children, one, sameGpXml, textOf } from './gp-tree.mjs'

function opening(part) {
  return children(one(part, 'Automations'), 'Automation').filter(event => Number(textOf(event, 'Bar')) === 0)
}

// A pickup belongs to the entire score. Re-read the length after the edit:
// deleting a track or shortening a note in a different voice can change it.
export function checkPickup(before, { score, tree }) {
  const first = score.masterBars[0]
  if (!first.isAnacrusis) return
  const previous = before.score.masterBars[0]
  const length = first.calculateDuration(), full = first.calculateDuration(false)
  const sameLength = previous.isAnacrusis && previous.isFreeTime === first.isFreeTime &&
    previous.calculateDuration(false) === full && previous.calculateDuration() === length
  if (!sameLength) {
    if (first.isFreeTime) throw new Error('못갖춘마디와 자유 박자 중 하나를 선택하세요.')
    if (!(length > 0)) throw new Error('첫 마디에 음표나 쉼표를 넣고 못갖춘마디를 지정하세요.')
    if (length > full) throw new Error('첫 마디가 박자표보다 깁니다. 모든 트랙의 성부를 확인하세요.')
    if (score.masterBars.length > 1 && score.masterBars[1].start !== length)
      throw new Error('못갖춘마디 뒤의 연주 시작 위치를 확인할 수 없습니다.')
  }

  // GPIF uses a fraction of a full measure, including for pickups. Do
  // not move an event to a different beat to squeeze it into the bar.
  function checkLane(part, original) {
    const events = opening(part)
    if (!events.length) return
    // Let an unrelated edit preserve imported points verbatim. A new
    // point must fit even when no one has changed the pickup duration.
    if (sameLength && original) {
      const prior = opening(original)
      if (prior.length === events.length && events.every((event, i) => sameGpXml(event, prior[i]))) return
    }
    for (const event of events) {
      const position = Number(textOf(event, 'Position'))
      if (position === 1 && textOf(event, 'Type') === 'SustainPedal') continue
      if (!(position >= 0 && gpifOffset(first, position) < length))
        throw new Error('첫 마디의 변화 지점이 못갖춘마디를 벗어납니다. 빠르기와 트랙별 변화 위치를 확인하세요.')
    }
  }
  checkLane(one(tree.root, 'MasterTrack'), one(before.tree.root, 'MasterTrack'))
  for (const id of tree.order) {
    const prior = before.tree.parts.has(id) ? before.tree.row('Tracks', id) : null
    checkLane(tree.row('Tracks', id), prior)
  }
}
