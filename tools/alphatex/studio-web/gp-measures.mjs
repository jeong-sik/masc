import { append, attr, child, children, field, gpPlace, integer, one, refs, textOf, words } from './gp-tree.mjs'

export const songFields = {
  Title: '제목', SubTitle: '부제', Artist: '아티스트', Album: '앨범', Words: '작사',
  Music: '작곡', Copyright: '저작권', Tabber: '채보', Instructions: '연주 지시', Notices: '메모',
}
export const feels = {
  Triplet8th: '8분 스윙', Triplet16th: '16분 스윙', Dotted8th: '점8분 리듬',
  Dotted16th: '점16분 리듬', Scottish8th: '역점8분 리듬', Scottish16th: '역점16분 리듬',
}
export const targets = { Segno: '세뇨', SegnoSegno: '두 겹 세뇨', Coda: '코다', DoubleCoda: '두 겹 코다', Fine: 'Fine' }
export const jumps = {
  DaCapo: 'D.C.', DaCapoAlFine: 'D.C. al Fine', DaCapoAlCoda: 'D.C. al Coda', DaCapoAlDoubleCoda: 'D.C. al 𝄌𝄌',
  DaSegno: 'D.S.', DaSegnoAlFine: 'D.S. al Fine', DaSegnoAlCoda: 'D.S. al Coda', DaSegnoAlDoubleCoda: 'D.S. al 𝄌𝄌',
  DaSegnoSegno: 'D.S.S.', DaSegnoSegnoAlFine: 'D.S.S. al Fine', DaSegnoSegnoAlCoda: 'D.S.S. al Coda',
  DaSegnoSegnoAlDoubleCoda: 'D.S.S. al 𝄌𝄌', DaCoda: 'To Coda', DaDoubleCoda: 'To Double Coda',
}
const flag = (node, tag, on) => field(node, tag, on ? '' : null)

export function creditValue(score, key) {
  const value = textOf(score, key)
  if (!value && (key === 'Words' || key === 'Music')) return textOf(score, 'WordsAndMusic')
  return value
}

export function setCredits(values) {
  return tree => {
    const score = child(tree.root, 'Score')
    const words = creditValue(score, 'Words'), music = creditValue(score, 'Music')
    for (const [key, value] of Object.entries(values)) {
      if (!Object.hasOwn(songFields, key) || typeof value !== 'string') throw new Error('곡 정보 항목을 확인하세요.')
      field(score, key, value)
    }
    if ('Words' in values || 'Music' in values) {
      // A single joint credit supplies both fields until one is changed.
      if (!('Words' in values)) field(score, 'Words', words)
      if (!('Music' in values)) field(score, 'Music', music)
      const author = textOf(score, 'Words')
      field(score, 'WordsAndMusic', author === textOf(score, 'Music') ? author : '')
    }
  }
}

export function measureFields({ master, measure, bar }) {
  const repeat = one(master, 'Repeat'), key = one(master, 'Key'), section = one(master, 'Section')
  const [numerator, denominator] = textOf(master, 'Time').split('/').map(Number)
  return {
    numerator, denominator, clef: textOf(measure, 'Clef'), key: Number(textOf(key, 'AccidentalCount')),
    minor: textOf(key, 'Mode').toLowerCase() === 'minor', free: !!one(master, 'FreeTime'),
    pickup: bar.masterBar.isAnacrusis,
    double: !!one(master, 'DoubleBar'), start: attr(repeat, 'start') === 'true',
    times: attr(repeat, 'end') === 'true' ? Number(attr(repeat, 'count')) : 0,
    endings: refs(master, 'AlternateEndings').join(', '),
    label: textOf(section, 'Letter'), section: textOf(section, 'Text'),
    feel: textOf(master, 'TripletFeel'), target: textOf(one(master, 'Directions'), 'Target'),
    jump: textOf(one(master, 'Directions'), 'Jump'),
  }
}

export function writeSection(master, { label, section }) {
  if (!section && !label) return one(master, 'Section')?.remove()
  const symbol = child(master, 'Section')
  field(symbol, 'Letter', label)
  field(symbol, 'Text', section)
}

// A repeat count includes the first pass. It does not duplicate any bars.
export function setMeasure(pos, changes) {
  return (tree, score) => {
    const place = gpPlace(tree, score, pos, 'clef' in changes ? 'bar' : 'read')
    const { master, measure } = place, values = { ...measureFields(place), ...changes }
    if ('times' in changes || 'start' in changes) {
      if (values.times !== 0) integer(values.times, 2, 32, '연주 횟수')
      if (!values.start && !values.times) one(master, 'Repeat')?.remove()
      else {
        const repeat = child(master, 'Repeat')
        repeat.setAttribute('start', String(values.start))
        repeat.setAttribute('end', String(values.times > 0))
        if (values.times) repeat.setAttribute('count', String(values.times))
        else repeat.removeAttribute('count')
      }
    }
    if ('endings' in changes) {
      const passes = words(values.endings.replaceAll(',', ' ')).map(n => integer(Number(n), 1, 8, '반복 괄호'))
      field(master, 'AlternateEndings', passes.length ? [...new Set(passes)].sort().join(' ') : null)
    }
    if ('denominator' in changes || 'numerator' in changes) {
      const n = integer(values.numerator, 1, 255, '박자')
      if (![1, 2, 4, 8, 16, 32, 64].includes(values.denominator)) throw new Error('박자표의 분모를 확인하세요.')
      field(master, 'Time', n + '/' + values.denominator)
    }
    if ('key' in changes || 'minor' in changes) {
      const key = child(master, 'Key')
      field(key, 'AccidentalCount', integer(values.key, -7, 7, '조표'))
      field(key, 'Mode', values.minor ? 'Minor' : 'Major')
    }
    if ('clef' in changes) {
      if (!measure || !['G2', 'F4', 'C3', 'C4', 'Neutral'].includes(values.clef))
        throw new Error('이 보표의 음자리표를 확인하세요.')
      field(measure, 'Clef', values.clef)
    }
    if ('label' in changes || 'section' in changes) writeSection(master, values)
    if ('free' in changes) flag(master, 'FreeTime', values.free)
    if ('pickup' in changes) {
      if (pos.bar !== 0 || typeof values.pickup !== 'boolean')
        throw new Error('첫 마디에서만 못갖춘마디를 지정하거나 해제할 수 있습니다.')
      flag(one(tree.root, 'MasterTrack'), 'Anacrusis', values.pickup)
    }
    if ('double' in changes) flag(master, 'DoubleBar', values.double)
    if ('feel' in changes) {
      if (values.feel && !Object.hasOwn(feels, values.feel)) throw new Error('리듬 종류를 선택하세요.')
      field(master, 'TripletFeel', values.feel || null)
    }
    for (const [key, tag, allowed] of [['target','Target',targets], ['jump','Jump',jumps]]) {
      if (!(key in changes)) continue
      if (values[key] && !Object.hasOwn(allowed, values[key])) throw new Error('이동 기호를 선택하세요.')
      const directions = child(master, 'Directions')
      field(directions, tag, values[key] || null)
      if (!directions.children.length) directions.remove()
    }
    return reopened => {
      const bar = reopened.score.masterBars[pos.bar]
      if ('pickup' in changes && bar.isAnacrusis !== values.pickup)
        throw new Error('못갖춘마디 설정을 다시 읽지 못했습니다.')
      if (('times' in changes && (bar.isRepeatEnd ? bar.repeatCount : 0) !== values.times)
        || ('start' in changes && bar.isRepeatStart !== values.start))
        throw new Error('도돌이표를 다시 읽지 못했습니다.')
    }
  }
}

function automation(parent, type, at, ratio) {
  return children(one(parent, 'Automations'), 'Automation').find(node => textOf(node, 'Type') === type
    && Number(textOf(node, 'Bar')) === at && Number(textOf(node, 'Position')) === ratio)
}

// GP readers link successive pedals in document order. Insert at the
// written position even when the player entered the release first.
function insertAutomation(parent, type, bar, ratio) {
  const list = child(parent, 'Automations')
  const next = children(list, 'Automation').find(node => {
    if (textOf(node, 'Type') !== type) return false
    const index = Number(textOf(node, 'Bar'))
    return index > bar || index === bar && Number(textOf(node, 'Position')) > ratio
  })
  const node = append(list, 'Automation')
  if (next) list.insertBefore(node, next)
  return node
}

export const tempoUnits = { 1: '8분음표', 2: '4분음표', 3: '점4분음표', 4: '2분음표', 5: '점2분음표' }

export function checkedBpm(value) {
  if (!Number.isFinite(value) || value < 10 || value > 999) throw new Error('BPM은 10부터 999까지 입력하세요.')
  return value
}

export function readTempo(node) {
  const [bpm = '', unit] = words(textOf(node, 'Value'))
  // GPIF's single-value encoding uses an eighth note. A new marking
  // starts with a quarter note.
  return { bpm, unit: unit ?? (node ? '1' : '2'), linear: textOf(node, 'Linear').toLowerCase() === 'true' }
}

export function tempoAt(tree, index, ratio = 0) {
  return readTempo(automation(one(tree.root, 'MasterTrack'), 'Tempo', index, ratio))
}

export function writeAutomation(node, type, bar, position, linear, visible) {
  field(node, 'Type', type)
  if (linear !== undefined) field(node, 'Linear', String(linear))
  field(node, 'Bar', bar)
  field(node, 'Position', position)
  if (visible !== undefined) field(node, 'Visible', String(visible))
}

export function writeTempo(node, bpm, unit) {
  field(node, 'Value', checkedBpm(bpm) + ' ' + unit)
}

export function pedalAt(place, index, ratio = 0) {
  const current = automation(place.part, 'SustainPedal', index, ratio)
  const [, state] = words(textOf(current, 'Value'))
  return state === '1' ? 'down' : state === '3' ? 'up' : ''
}

export function setAutomation(pos, type, ratio, value, linear, unit) {
  return (tree, score) => {
    if (!['Tempo', 'SustainPedal'].includes(type) || !Number.isFinite(ratio) || ratio < 0 || ratio >= 1)
      throw new Error('마디 안의 위치를 확인하세요.')
    // A tempo point in the graph addresses the master bar alone. A pedal
    // belongs to the selected track and needs a valid staff address.
    integer(pos.bar, 0, tree.masters.length - 1, '마디 번호')
    const parent = type === 'Tempo' ? one(tree.root, 'MasterTrack') : gpPlace(tree, score, pos).part
    const prior = automation(parent, type, pos.bar, ratio)
    if (value === null) {
      prior?.remove()
      return
    }
    const original = tempoAt(tree, pos.bar, ratio)
    const node = prior ?? insertAutomation(parent, type, pos.bar, ratio)
    const ramp = prior && linear === undefined ? undefined : linear ?? false
    writeAutomation(node, type, pos.bar, ratio, ramp, prior ? undefined : true)
    if (type === 'Tempo') {
      const reference = unit ?? original.unit
      if (!Object.hasOwn(tempoUnits, reference) && reference !== original.unit)
        throw new Error('빠르기의 기준 음표를 확인하세요.')
      writeTempo(node, value, reference)
    }
    else if (value === 'down' || value === 'up') field(node, 'Value', value === 'down' ? '0 1' : '0 3')
    else throw new Error('서스테인 페달 위치를 고르세요.')
  }
}

export { setBeatText } from './gp-lyrics.mjs'
