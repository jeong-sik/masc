import { standardFrets } from '../studio-sheet.mjs'
import { checkTuning } from './ascii-tab-values.mjs'
import { attr, child, children, field, integer, one, property, setProperty, textOf } from './gp-tree.mjs'

export const minStrings = 3, maxStrings = 10

export function selectedStaff(score, { track, staff }) {
  integer(track, 0, score.tracks.length - 1, '트랙')
  const staves = score.tracks[track].staves
  return staves[integer(staff, 0, staves.length - 1, '보표')]
}

export function instrumentNodes(tree, pos) {
  const part = tree.row('Tracks', tree.order[pos.track])
  if (!part) throw new Error('악보 파일의 트랙을 찾을 수 없습니다.')
  const stave = children(one(part, 'Staves'), 'Staff')[pos.staff]
  return { part, stave }
}

// The reader supplies a preset name even when the player cleared Label.
// Read the stored value to distinguish a blank label from a custom name.
export function tuningLabel(tree, score, pos) {
  const staff = selectedStaff(score, pos)
  if (staff.isPercussion || !staff.isStringed) return ''
  const { part, stave } = instrumentNodes(tree, pos)
  const label = one(property(stave, 'Tuning') ?? property(part, 'Tuning'), 'Label')
  if (!label) return ''
  // Keep spaces inside CDATA but ignore indentation around it.
  let name = ''
  for (const node of label.childNodes) {
    if (node.nodeType === node.CDATA_SECTION_NODE) name += node.data
    if (node.nodeType === node.TEXT_NODE) name += node.data.trim()
  }
  return name
}

function checkPartialCapo(owner) {
  const seen = new Set()
  for (const group of children(owner, 'Properties')) for (const prop of children(group, 'Property')) {
    const name = attr(prop, 'name')
    if (name !== 'PartialCapoFret' && name !== 'PartialCapoStringFlags') continue
    const key = name === 'PartialCapoFret' ? 'Fret' : 'Bitset'
    if (seen.has(name) || prop.childElementCount !== 1 || !/^0+$/u.test(textOf(prop, key).trim()))
      throw new Error('부분 카포가 있는 보표는 줄마다 시작 위치가 달라 운지를 계산할 수 없습니다.')
    seen.add(name)
  }
}

// GPIF can put properties on the track or on an individual staff.
// AlphaTab exposes the effective open pitches and capo but not FretCount.
export function writtenInstrument(tree, score, pos) {
  const staff = selectedStaff(score, pos)
  if (staff.isPercussion || !staff.isStringed) return null
  const { part, stave } = instrumentNodes(tree, pos)
  // A zero-filled staff mask cannot rule out a partial capo on the part.
  checkPartialCapo(stave)
  checkPartialCapo(part)
  const setting = key => property(stave, key) ?? property(part, key)
  const count = setting('FretCount')
  const frets = count ? integer(Number(textOf(count, 'Fret')), 1, 127, '마지막 프렛') : standardFrets
  const capo = integer(staff.capo, 0, frets, '카포')
  const tuning = [...staff.tuning]
  checkTuning(tuning.map(() => ''), tuning, capo)
  return { tuning, capo, frets }
}

export const sameTuning = (a, b) => a.length === b.length && a.every((value, i) => value === b[i])

export function changedInstrument(current, { tuning, capo, keep, frets = current?.frets, label = current?.label ?? '' }) {
  if (!current) throw new Error('줄과 프렛이 있는 보표를 선택하세요.')
  if (keep !== 'pitch' && keep !== 'frets') throw new Error('실음과 운지 중 무엇을 유지할지 고르세요.')
  integer(frets, 1, 127, '마지막 프렛')
  integer(capo, 0, frets, '카포')
  if (!Array.isArray(tuning) || tuning.length < minStrings || tuning.length > maxStrings)
    throw new Error('1번 줄부터 개방현을 ' + minStrings + '~' + maxStrings + '개 지정하세요.')
  checkTuning(tuning.map(() => ''), tuning, capo)
  const renamed = label !== (current.label ?? '')
  if (renamed && (typeof label !== 'string' || /[\p{Cc}\p{Cs}\u2028\u2029\ufffe\uffff]/u.test(label) || label && !label.trim()))
    throw new Error('조율 이름을 한 줄로 입력하거나 이름을 지우세요.')
  if (capo === current.capo && sameTuning(tuning, current.tuning) && frets === current.frets && !renamed)
    throw new Error('조율, 카포, 마지막 프렛이나 조율 이름을 바꾸세요.')
  return { tuning: [...tuning], capo, frets, label }
}

export function writeInstrument(tree, staff, pos, current, { tuning, capo, frets, label }) {
  const { part, stave } = instrumentNodes(tree, pos)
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
  if (frets !== current.frets) {
    for (const owner of targets('FretCount')) setProperty(owner, 'FretCount', 'Fret', frets)
  }
  if (tuning.length !== current.tuning.length) {
    // Only the neutral mask can be resized without a bit-order convention.
    const key = 'PartialCapoStringFlags'
    if (property(stave, key) || property(part, key))
      for (const owner of targets(key)) setProperty(owner, key, 'Bitset', '0'.repeat(tuning.length))
  }
  const renamed = label !== current.label, retuned = !sameTuning(tuning, current.tuning)
  if (renamed || retuned) {
    // The GP reader reads Label only on a staff. Keep part-level pitches
    // in sync for a single staff and copy inherited metadata on override.
    const inherited = property(part, 'Tuning')
    if (stave && inherited && !property(stave, 'Tuning') && (renamed || !single))
      child(stave, 'Properties').appendChild(inherited.cloneNode(true))
    const pitches = [...tuning].reverse().join(' ')
    for (const owner of targets('Tuning')) {
      if (retuned || !property(owner, 'Tuning')) setProperty(owner, 'Tuning', 'Pitches', pitches)
      if (renamed) {
        const prop = property(owner, 'Tuning')
        // The GP reader trims ordinary text. CDATA keeps a player's
        // spacing, split only if the name itself contains the terminator.
        const target = child(prop, 'Label')
        target.replaceChildren()
        for (const text of label.split(/(?<=\]\])(?=>)/u)) target.appendChild(tree.doc.createCDATASection(text))
        field(prop, 'LabelVisible', label ? 'true' : 'false')
      }
    }
  }
}
