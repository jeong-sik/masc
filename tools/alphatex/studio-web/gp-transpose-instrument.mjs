import { standardFrets } from '../studio-sheet.mjs'
import { checkTuning } from './ascii-tab-values.mjs'
import { children, field, integer, one, property, setProperty, textOf } from './gp-tree.mjs'

export function selectedStaff(score, { track, staff }) {
  integer(track, 0, score.tracks.length - 1, '트랙')
  const staves = score.tracks[track].staves
  return staves[integer(staff, 0, staves.length - 1, '보표')]
}

function settings(tree, pos) {
  const part = tree.row('Tracks', tree.order[pos.track])
  const stave = children(one(part, 'Staves'), 'Staff')[pos.staff]
  if (!part) throw new Error('악보 파일의 트랙을 찾을 수 없습니다.')
  return { part, stave }
}

// GPIF can put properties on the track or on an individual staff.
// AlphaTab exposes the effective open pitches and capo but not FretCount.
export function writtenInstrument(tree, score, pos) {
  const staff = selectedStaff(score, pos)
  if (staff.isPercussion || !staff.isStringed) return null
  const { part, stave } = settings(tree, pos)
  const setting = key => property(stave, key) ?? property(part, key)
  const partial = textOf(setting('PartialCapoFret'), 'Fret')
  const flags = textOf(setting('PartialCapoStringFlags'), 'Bitset')
  if (Number(partial) !== 0 || Number(flags) !== 0)
    throw new Error('부분 카포가 있는 보표는 줄마다 시작 위치가 달라 운지를 계산할 수 없습니다.')
  const count = setting('FretCount')
  const frets = count ? integer(Number(textOf(count, 'Fret')), 1, 127, '마지막 프렛') : standardFrets
  const capo = integer(staff.capo, 0, frets, '카포')
  const tuning = [...staff.tuning]
  checkTuning(tuning.map(() => ''), tuning, capo)
  return { tuning, capo, frets }
}

export function changedInstrument(current, { tuning, capo, keep }) {
  if (!current) throw new Error('줄과 프렛이 있는 보표를 선택하세요.')
  if (keep !== 'pitch' && keep !== 'frets') throw new Error('실음과 운지 중 무엇을 유지할지 고르세요.')
  integer(capo, 0, current.frets, '카포')
  checkTuning(current.tuning.map(() => ''), tuning, capo)
  if (capo === current.capo && tuning.every((n, i) => n === current.tuning[i]))
    throw new Error('조율이나 카포 위치를 바꾸세요.')
  return { tuning: [...tuning], capo, frets: current.frets }
}

export function writeInstrument(tree, staff, pos, { tuning, capo }) {
  const { part, stave } = settings(tree, pos)
  const single = staff.track.staves.length === 1
  if (!stave && !single) throw new Error('이 파일에서는 선택한 보표의 조율을 따로 바꿀 수 없습니다.')
  function targets(key) {
    // A single-staff GP can keep this property only on the track.
    // Keep its existing owner so it cannot be shadowed on the next edit.
    if (!stave) return [part]
    if (!single || !property(part, key)) return [stave]
    return property(stave, key) ? [stave, part] : [part]
  }
  if (capo !== staff.capo) {
    for (const owner of targets('CapoFret')) setProperty(owner, 'CapoFret', 'Fret', capo)
  }
  if (tuning.some((n, i) => n !== staff.tuning[i])) {
    // GPIF stores the lowest string first. Only replace a preset name,
    // since a player may have given this tuning a separate label.
    const pitches = [...tuning].reverse().join(' ')
    const Tuning = staff.stringTuning.constructor
    const oldPreset = Tuning.findTuning(staff.tuning)
    for (const owner of targets('Tuning')) {
      setProperty(owner, 'Tuning', 'Pitches', pitches)
      const prop = property(owner, 'Tuning')
      if (oldPreset && textOf(prop, 'Label') === oldPreset.name)
        field(prop, 'Label', Tuning.findTuning(tuning)?.name ?? '')
    }
  }
}
