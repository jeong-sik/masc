// A measure number is a visit in playback order. Position is the fraction
// of that visit, with an omitted position denoting its downbeat.
export function markerAddress({ bar, position = 0 }) {
  if (!Number.isSafeInteger(bar) || bar < 1) throw new Error('마디 번호는 1 이상의 정수로 입력하세요.')
  if (!Number.isFinite(position) || position < 0 || position >= 1)
    throw new Error('마디 안의 위치는 0% 이상 100% 미만으로 입력하세요. 다음 마디 시작은 0%입니다.')
  return position === 0 ? { bar } : { bar, position }
}

export const markerKey = ({ bar, position = 0 }) => bar + '/' + position
export const firstPoint = ({ bar, position = 0 }) => bar === 1 && position === 0
export const compareMarkers = ({ bar, position = 0 }, { bar: next, position: offset = 0 }) =>
  bar - next || position - offset

const digits = 6
export const percentOf = ({ position = 0 }) => Number((position * 100).toFixed(digits))
export function markerLabel({ bar, position = 0 }) {
  return bar + '마디' + (position ? ' ' + percentOf({ position }) + '%' : '')
}
