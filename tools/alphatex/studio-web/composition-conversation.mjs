import { pitchName } from './piano-roll.mjs'
import { styles } from './harmony.mjs'

const beats = new Intl.NumberFormat('ko-KR', { maximumFractionDigits: 3 })
const movement = n => n ? (n > 0 ? '+' : '−') + Math.abs(n) + '반음' : '같은 높이'

export function continuation(pitch, evidence) {
  if (!evidence?.intervals.length) return null
  const step = pitch - evidence.lastPitch
  const total = evidence.intervals.length
  const same = evidence.intervals.filter(interval => interval === step).length
  return { same, total, step, label: movement(step) + ' · 같은 진행 ' + same + '/' + total + '곡' }
}

function connection({ attacks, ideas }) {
  const last = attacks.at(-1)
  const land = ideas.find(i => i.kind === 'land')
  if (!last || !land) return '첫 음을 짚고 앞 마디부터 이어 들어 보세요.'
  const distance = land.pitch - last.pitch
  return '마지막 윗음 ' + pitchName(last.pitch) + '에서 ' + pitchName(land.pitch) + '까지 ' +
    movement(distance) + '. ' + (distance ? '두 음 사이를 쉬지 않고 이어 보세요.' : '새로 짚을 때와 길게 이을 때를 비교하세요.')
}

function contrast({ ideas, current }, _state, evidence) {
  if (evidence?.intervals.length) {
    const different = ideas.find(i => continuation(i.pitch, evidence).same === 0)
    if (different) return pitchName(different.pitch) + '으로 가면 비교한 구간들과 다음 음정이 달라집니다.'
    if (ideas.length) return '후보마다 같은 진행이 있네요. 음높이는 두고 첫 음을 늦춰 보세요.'
  }
  const fresh = current.classes.size && ideas.find(i => i.fresh)
  return fresh ? pitchName(fresh.pitch) + '은 이 구간에 없던 음입니다. 가장 가까운 후보와 번갈아 들어 보세요.'
    : '앞 구간의 리듬은 유지하고 두 번째 음의 방향을 바꿔 보세요.'
}

function rhythm({ attacks }, { song, range }) {
  if (!attacks.length) return '이 구간에는 새로 짚은 음이 없습니다. 첫 박과 뒷박에 각각 들어와 보세요.'
  const last = attacks.at(-1)
  const space = range.endTick - last.tick - last.duration
  const tail = space > 0 ? '마지막 윗음 뒤로 ' + beats.format(space / song.ppq) + '박이 남습니다.'
    : '마지막 윗음이 구간 끝까지 이어집니다.'
  const gap = attacks.length > 1 ? '마지막 두 번의 시작 간격은 ' +
    beats.format((last.tick - attacks.at(-2).tick) / song.ppq) + '박입니다.' : ''
  return [gap, tail, space > 0 ? '같은 간격만큼 늦게 들어와 보세요.' : '다음 첫 박을 비워 보세요.',
    '4분음표를 한 박으로 셉니다.'].filter(Boolean).join(' ')
}

function chords({ current, target }) {
  const shared = current.chord?.notes.filter(note => target?.chord?.notes.some(tone => tone.pc === note.pc))
  if (shared?.length) return '두 코드에 공통으로 있는 ' + shared.map(note => note.name).join(', ') +
    ' 중 한 음을 길게 두고 나머지 음만 바꿔 보세요.'
  const tension = target?.tensions[0]
  if (tension) return tension.name + '을 짧게 짚은 다음 반음 아래 ' + tension.resolves + '에서 멈춰 보세요.'
  return target?.chord ? '다음 코드 ' + target.chord.symbol + '의 구성음으로 먼저 내려앉아 보세요.'
    : '지금 구간과 다음 마디의 코드를 지정하면 공통음을 찾을 수 있습니다.'
}

function section({ current, next, attacks }) {
  const now = current.selected?.label, later = next?.selected?.label
  if (later && later !== now) return later + '에 들어서기 전에 한 박 쉬고, 첫 음의 길이를 늘려 보세요.'
  if (attacks.length < 2) return '긴 음을 이어 도입부로 쓰거나, 짧게 끊고 다음 구간에 답을 남겨 보세요.'
  const first = attacks[0].pitch, last = attacks.at(-1).pitch
  return (now ? now + '의 ' : '') + '첫 윗음에서 마지막까지 ' + movement(last - first) + '. ' +
    (last > first ? '후렴에서는 같은 높이를 반복해 상승을 잠시 멈춰 보세요.'
      : '후렴을 향해 첫 음을 높이고, 첫 구간의 리듬을 다시 써 보세요.')
}

export const topics = new Map([
  ['connect', { label: '이어 가기', suggest: connection,
    question: '연결할 첫 음과 색다른 대안, 길게 머물 때 주의할 음을 이유와 함께 알려 주세요.' }],
  ['contrast', { label: '다른 진행', suggest: contrast,
    question: '이 구간과 다른 방향으로 전개할 첫 음을 제안하고, 지금의 느낌을 살릴 방법도 알려 주세요.' }],
  ['rhythm', { label: '리듬과 쉼', suggest: rhythm,
    question: '마지막 음의 길이와 다음 첫 박의 쉼을 바꿔 볼 두 가지 방법을 설명해 주세요.' }],
  ['chord', { label: '코드 연결', suggest: chords,
    question: '코드가 바뀔 때 이어 둘 음과 짧게 지나갈 음, 다음 베이스와의 관계를 알려 주세요.' }],
  ['section', { label: '다음 섹션', suggest: section,
    question: '이 구간을 반복할지 후렴이나 브리지로 넘어갈지 추천하고, 음역과 리듬을 어떻게 바꿀지 알려 주세요.' }],
])

// Build the draft only from this selection. Reference titles, pitches and
// the recommendation derived from them stay in the local listening view.
export function questionFor(topic, style, scope, here, upcoming) {
  return scope + ' · ' + here + '\n' + (upcoming ? upcoming + ' ' : '') +
    styles.get(style).name + ' 느낌으로 ' + topics.get(topic).question
}
