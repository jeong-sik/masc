import { gpifOffset } from '../score-mix.mjs'
import { children, one, textOf } from './gp-tree.mjs'

// A pickup belongs to the entire score. Re-read the length after the edit:
// deleting a track or shortening a note in a different voice can change it.
export function checkPickup(before, { score, tree }) {
  const first = score.masterBars[0]
  if (!first.isAnacrusis) return
  const previous = before.masterBars[0]
  const length = first.calculateDuration(), full = first.calculateDuration(false)
  if (previous.isAnacrusis && previous.isFreeTime === first.isFreeTime &&
      previous.calculateDuration(false) === full && previous.calculateDuration() === length) return

  if (first.isFreeTime) throw new Error('못갖춘마디와 자유 박자 중 하나를 선택하세요.')
  if (!(length > 0)) throw new Error('첫 마디에 음표나 쉼표를 넣고 못갖춘마디를 지정하세요.')
  if (length > full) throw new Error('첫 마디가 박자표보다 깁니다. 모든 트랙의 성부를 확인하세요.')
  if (score.masterBars.length > 1 && score.masterBars[1].start !== length)
    throw new Error('못갖춘마디 뒤의 연주 시작 위치를 확인할 수 없습니다.')

  // GPIF uses a fraction of a full measure, including for pickups. Do
  // not move an event to a different beat to squeeze it into the bar.
  const parts = [one(tree.root, 'MasterTrack'), ...tree.order.map(id => tree.row('Tracks', id))]
  for (const part of parts) for (const event of children(one(part, 'Automations'), 'Automation')) {
    if (Number(textOf(event, 'Bar')) !== 0) continue
    const position = Number(textOf(event, 'Position'))
    if (position === 1 && textOf(event, 'Type') === 'SustainPedal') continue
    if (!(position >= 0 && gpifOffset(first, position) < length))
      throw new Error('첫 마디의 변화 지점이 못갖춘마디를 벗어납니다. 빠르기와 트랙별 변화 위치를 확인하세요.')
  }
}
