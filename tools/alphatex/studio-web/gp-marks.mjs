import { attr, child, field, gpPlace, integer, one, property, setProperty, textOf } from './gp-tree.mjs'

const fingers = { P: '엄지', I: '검지', M: '중지', A: '약지', C: '소지' }
const direction = { Up: '올림 ↑', Down: '내림 ↓' }
const vibrato = { Slight: '좁게', Wide: '넓게' }
const dynamic = ['PPP', 'PP', 'P', 'MP', 'MF', 'F', 'FF', 'FFF']
const rasgueado = ['ii_1','mi_1','mii_1','mii_2','pmp_1','pmp_2','pei_1','pei_2','pai_1','pai_2',
  'ami_1','ami_2','ppp_1','amii_1','amip_1','eami_1','eamii_1','peami_1']
const enable = 'Enable'

// Each menu entry addresses a GPIF field, a typed property or a mask.
// An incoming slide must survive a change to the outgoing slide.
export const noteMarks = [
  { key: 'PalmMuted', label: '팜 뮤트', prop: enable },
  { key: 'LetRing', label: '렛 링' },
  { key: 'Muted', label: '데드 노트', prop: enable },
  { key: 'AntiAccent', label: '고스트 노트', on: 'normal' },
  { key: 'Staccato', label: '스타카토', mask: 1 },
  { key: 'Accent', label: '악센트', mask: 4 | 8 | 16, options: { 8: '보통', 4: '강하게', 16: '테누토' } },
  { key: 'HopoOrigin', label: '해머온 · 풀오프', prop: enable },
  { key: 'Tapped', label: '태핑', prop: enable },
  { key: 'LeftHandTapped', label: '왼손 태핑', prop: enable },
  { key: 'SlideIn', label: '진입 슬라이드', slide: 16 | 32, options: { 16: '아래에서', 32: '위에서' } },
  { key: 'SlideOut', label: '슬라이드', slide: 1 | 2 | 4 | 8 | 64 | 128, options: {
    1: '시프트', 2: '레가토', 4: '아래로', 8: '위로', 64: '피크로 아래로 긁기', 128: '피크로 위로 긁기' } },
  { key: 'Vibrato', label: '비브라토', options: vibrato },
  { key: 'HarmonicType', label: '하모닉스', prop: 'HType', options: {
    Natural: '내추럴', Artificial: '인공', Pinch: '피킹', Tap: '탭', Semi: '세미', Feedback: '피드백' } },
  { key: 'Ornament', label: '꾸밈음', options: {
    Turn: '턴', InvertedTurn: '역턴', UpperMordent: '위 모르덴트', LowerMordent: '아래 모르덴트' } },
  { key: 'LeftFingering', label: '왼손 운지', options: fingers },
  { key: 'RightFingering', label: '오른손 운지', options: fingers },
  { key: 'ShowStringNumber', label: '줄 번호', prop: enable },
]
export const beatMarks = [
  { key: 'Dynamic', label: '셈여림', options: Object.fromEntries(dynamic.map(x => [x, x.toLowerCase()])) },
  { key: 'PickStroke', label: '피킹', prop: 'Direction', options: direction },
  { key: 'Brush', label: '스트로크', prop: 'Direction', options: direction },
  { key: 'Arpeggio', label: '아르페지오', options: direction },
  { key: 'Slapped', label: '슬랩', prop: enable },
  { key: 'Popped', label: '팝', prop: enable },
  { key: 'DeadSlapped', label: '데드 슬랩' },
  { key: 'Slashed', label: '리듬 슬래시' },
  { key: 'Golpe', label: '골페', options: { Finger: '손가락', Thumb: '엄지' } },
  { key: 'Rasgueado', label: '라스게아도', prop: 'Rasgueado',
    options: Object.fromEntries(rasgueado.map(name => [name, name.replace('_', ' · ')])) },
  { key: 'Tremolo', label: '트레몰로 피킹', options: { '1/2': '한 줄', '1/4': '두 줄', '1/8': '세 줄' } },
  { key: 'Hairpin', label: '세기 변화', options: { Crescendo: '점점 세게', Decrescendo: '점점 여리게' } },
  { key: 'Fadding', label: '페이드', options: { FadeIn: '인', FadeOut: '아웃', VolumeSwell: '스웰' } },
  { key: 'Wah', label: '와 페달', options: { Open: '열기', Closed: '닫기' } },
  { key: 'VibratoWTremBar', label: '암 비브라토', prop: 'Strength', options: vibrato },
  { key: 'GraceNotes', label: '앞꾸밈음', options: { BeforeBeat: '박 앞에', OnBeat: '박 위에' } },
  { key: 'Ottavia', label: '옥타브 기호', options: { '8va': '8va', '8vb': '8vb', '15ma': '15ma', '15mb': '15mb' } },
  { key: 'UserTransposedPitchStemOrientation', label: '기둥', options: { Upward: '위로', Downward: '아래로' } },
]
const all = new Map([...noteMarks, ...beatMarks].map(item => [item.key, item]))
export const stringMark = key => ['HopoOrigin','PalmMuted','HarmonicType','SlideIn','SlideOut','ShowStringNumber'].includes(key)
const target = (place, item) => noteMarks.includes(item) ? place.head : place.pulse

export function readMark(place, item) {
  const node = target(place, item)
  if (item.slide || item.mask) {
    const flags = item.slide ? textOf(property(node, 'Slide'), 'Flags') : textOf(node, 'Accent')
    const selected = Number(flags) & (item.slide ?? item.mask)
    return item.options ? selected ? String(selected) : '' : !!selected
  }
  const element = item.prop ? one(property(node, item.key), item.prop) : one(node, item.key)
  return item.options ? element?.textContent ?? '' : !!element
}

export function setMark(pos, key, value) {
  const item = all.get(key)
  if (!item || (item.options ? typeof value !== 'string' || (value && !Object.hasOwn(item.options, value)) : typeof value !== 'boolean'))
    throw new Error('주법과 값을 다시 선택하세요.')
  const isNote = noteMarks.includes(item)
  return (tree, score) => {
    const place = gpPlace(tree, score, pos, isNote ? 'note' : 'beat')
    const node = target(place, item)
    if (!node) throw new Error(isNote ? '음표를 먼저 고르세요.' : '박을 먼저 고르세요.')
    if (value && stringMark(key) && !property(node, 'String')) throw new Error('줄과 프렛이 있는 음표에서 지정하세요.')
    if (item.slide) {
      const bits = (Number(textOf(property(node, 'Slide'), 'Flags')) & ~item.slide) | Number(value)
      setProperty(node, 'Slide', 'Flags', bits || null)
    } else if (item.mask) {
      const bits = (Number(textOf(node, 'Accent')) & ~item.mask) | Number(value)
      field(node, 'Accent', bits || null)
    } else {
      if (value && key === 'Brush') field(node, 'Arpeggio', null)
      if (value && key === 'Arpeggio') setProperty(node, 'Brush', 'Direction', null)
      if (key === 'HarmonicType' && !value) setProperty(node, 'HarmonicFret', 'HFret', null)
      if (key === 'HarmonicType' && value && !property(node, 'HarmonicFret')) {
        const fret = Number(textOf(property(node, 'Fret'), 'Fret'))
        setProperty(node, 'HarmonicFret', 'HFret', value === 'Natural' ? fret : 12)
      }
      const next = value ? item.options ? value : item.on ?? '' : null
      if (item.prop) setProperty(node, key, item.prop, next)
      else field(node, key, next)
    }
    return reopened => {
      if (readMark(gpPlace(reopened.tree, reopened.score, pos), item) !== value)
        throw new Error('다시 연 파일에서 ' + item.label + ' 기호가 달라졌습니다.')
    }
  }
}

const quarterTone = 25
const endPercent = 100
const curveFields = ['start', 'peak', 'end', 'from', 'to']

// The editor fixes the two endpoints at the start and end of the note.
// Refuse a different time span when copying, before any offsets are lost.
export function pitchCurve(place, arm, { exact = false } = {}) {
  if (arm ? !one(place.pulse, 'Whammy') : !property(place.head, 'Bended')) return null
  const propertyValue = suffix => {
    const raw = arm ? attr(one(place.pulse, 'Whammy'), suffix[0].toLowerCase() + suffix.slice(1))
      : textOf(property(place.head, 'Bend' + suffix), 'Float')
    if (exact && !raw.trim()) throw new Error('음높이 곡선에서 위치와 높이를 모두 확인할 수 없습니다.')
    return Number(raw)
  }
  if (exact && (propertyValue('OriginOffset') !== 0 || propertyValue('DestinationOffset') !== endPercent))
    throw new Error('음의 일부에 걸친 곡선은 다른 창으로 옮길 수 없습니다.')
  return { start: propertyValue('OriginValue') / quarterTone,
    peak: propertyValue('MiddleValue') / quarterTone, end: propertyValue('DestinationValue') / quarterTone,
    from: propertyValue('MiddleOffset1'), to: propertyValue('MiddleOffset2') }
}
export function checkPitchCurve(curve, arm) {
  if (!curve || typeof curve !== 'object' || Array.isArray(curve) || Object.keys(curve).length !== curveFields.length ||
      !curveFields.every(key => Object.hasOwn(curve, key)))
    throw new Error('음높이 곡선의 위치와 높이를 확인하세요.')
  for (const n of [curve.start, curve.peak, curve.end]) integer(n, arm ? -12 : 0, 12, '¼음')
  if (!Number.isFinite(curve.from) || !Number.isFinite(curve.to) ||
      curve.from < 0 || curve.to < curve.from || curve.to > endPercent)
    throw new Error('곡선의 두 위치는 0%에서 100% 사이에서 순서대로 지정하세요.')
}

export function setPitchCurve(pos, arm, curve) {
  return (tree, score) => {
    const { head, pulse } = gpPlace(tree, score, pos, arm ? 'beat' : 'note')
    if (arm ? !pulse : !head || !property(head, 'String')) throw new Error('지판에서 연주할 음표를 고르세요.')
    if (curve !== null) checkPitchCurve(curve, arm)
    const values = { OriginOffset: 0, MiddleOffset1: curve?.from, MiddleOffset2: curve?.to, DestinationOffset: endPercent,
      OriginValue: curve && curve.start * quarterTone, MiddleValue: curve && curve.peak * quarterTone,
      DestinationValue: curve && curve.end * quarterTone }
    if (arm) {
      if (!curve) one(pulse, 'Whammy')?.remove()
      else {
        const node = child(pulse, 'Whammy')
        for (const [key, n] of Object.entries(values)) node.setAttribute(key[0].toLowerCase() + key.slice(1), String(n))
      }
    } else {
      setProperty(head, 'Bended', 'Enable', curve ? '' : null)
      for (const [key, n] of Object.entries(values)) setProperty(head, 'Bend' + key, 'Float', curve ? n : null)
    }
  }
}
