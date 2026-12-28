import { children, one } from './gp-tree.mjs'
import { markerAddress } from './backing-markers.mjs'

// A printed measure has no stable GPIF id. Follow the master node through
// the edit, before serializing the private draft. A pasted copy is new.
// Only the editor and its undo snapshots keep these identities.
export function measureKeys(tree, keys = []) {
  const before = new Map(tree.masters.map((master, i) => [master, keys[i]]))
  return () => children(one(tree.root, 'MasterBars'), 'MasterBar')
    .map(master => before.get(master) ?? Symbol('measure'))
}

// One marker belongs to one occurrence. In particular, a second ending
// or repeated passage must not borrow the first visit's recorded sound.
export function recordedMeasures(keys, bars) {
  const visits = new Map()
  const played = bars.map(({ index }, i) => {
    const key = keys[index]
    if (!key) throw new Error('반주와 맞출 마디를 찾을 수 없습니다.')
    if (!visits.has(key)) visits.set(key, [])
    const sequence = visits.get(key)
    const pass = sequence.length
    sequence.push(i + 1)
    return { key, pass }
  })
  return markers => markers.map(({ bar, position, seconds, anchor = played[bar - 1] }, i) => {
    const number = anchor && visits.get(anchor.key)?.[anchor.pass]
    if (!number) throw new Error(bar + '마디의 연주가 사라졌습니다.')
    if (i === 0 && number !== 1) throw new Error('반주의 첫 동기화점이 첫 마디를 벗어났습니다.')
    return { ...markerAddress({ bar: number, position }), seconds, anchor }
  })
}
