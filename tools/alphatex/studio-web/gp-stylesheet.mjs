import { stylePath } from './gp-track-views.mjs'
import { patchStyle } from './gp-style-binary.mjs'

const partNames = ['숨김', '첫 단', '모든 단']
const names = ['전체 이름', '줄인 이름']
const side = ['가로', '세로']
const booleans = [false, true]
const stored = new Map()

function trackNames(suffix, label) {
  const key = suffix === 'Single' ? 'singleTrackTrackNamePolicy' : 'multiTrackTrackNamePolicy'
  const show = 'System/showTrackName' + suffix, mode = 'System/trackNameMode' + suffix
  stored.set(show, booleans)
  // GP modes 0 and 1 both mean the first system. Preserve the existing
  // encoding if the musician edits another option.
  stored.set(mode, [0, 1, 2])
  return {
    key, label, choices: partNames,
    edit(out, value) {
      out.set(show, value !== 0)
      if (value !== 0) out.set(mode, value === 1 ? 0 : 2)
    },
  }
}

function option(key, label, choices, path, convert = value => value) {
  stored.set(path, choices ? Array.from(choices.keys(), convert) : booleans)
  return { key, label, choices, edit: (out, value) => out.set(path, convert(value)) }
}
const flag = (key, label, path) => option(key, label, null, path)
const shortName = (key, label, suffix) => option(key, label, names,
  'System/shortTrackNameOn' + suffix, value => value === 1)
const orientation = (key, label, suffix) => option(key, label, side,
  'System/horizontalTrackNameOn' + suffix, value => value === 0)

// The GP values of some controls are not the ordinal values exposed by
// the renderer. Only these known keys can be changed by a style file.
export const fields = [
  option('barNumber', '마디 번호', ['모든 마디', '단의 첫 마디', '숨김'], 'System/barIndexDrawType'),
  trackNames('Single', '파트보에서 트랙 이름'),
  trackNames('Multi', '총보에서 트랙 이름'),
  shortName('firstSystemTrackNameMode', '첫 단의 이름', 'FirstSystem'),
  shortName('otherSystemsTrackNameMode', '이후 단의 이름', 'OtherSystems'),
  orientation('firstSystemTrackNameOrientation', '첫 단의 이름 방향', 'FirstSystem'),
  orientation('otherSystemsTrackNameOrientation', '이후 단의 이름 방향', 'OtherSystems'),
  option('bracketExtendMode', '괄호로 묶기', ['없음', '같은 트랙의 보표', '비슷한 악기'], 'System/bracketExtendMode'),
  flag('extendBarLines', '보표 사이 세로줄 연결', 'System/ExtendedBarLines'),
  flag('useSystemSignSeparator', '총보 단 사이 구분 기호', 'Global/useSystemSignSeparator'),
  flag('hideDynamics', '셈여림 기호 숨기기', 'StandardNotation/hideDynamics'),
  flag('globalDisplayTuning', '조율 표시', 'Global/DisplayTuning'),
  option('tuningDisplayMode', '조율 위치', ['악보 위', '각 보표'], 'Global/TuningDisplayMode',
    value => value === 0 ? 2 : 0),
  flag('globalDisplayChordDiagramsOnTop', '악보 위에 코드 그림 모으기', 'Global/DrawChords'),
  flag('globalDisplayChordDiagramsInScore', '악보 안에 코드 그림 표시', 'System/drawChordInScore'),
]

const staves = ['scoreConfig', 'tabConfig', 'numberedConfig', 'slashConfig']
export function notationStyle(score) {
  const style = score.stylesheet
  const bar = style.scoreConfig.barNumber
  if (staves.some(name => style[name].barNumber !== bar))
    throw new Error('보표마다 다른 마디 번호 설정은 한 값으로 저장할 수 없습니다.')
  return checkedStyle(Object.fromEntries(fields.map(({ key }) => [key, key === 'barNumber' ? bar : style[key]])))
}

export function checkedStyle(input) {
  if (!input || typeof input !== 'object' || Array.isArray(input) || Object.keys(input).length !== fields.length)
    throw new Error('Music Studio의 악보 스타일 파일을 선택하세요.')
  const result = {}
  for (const { key, choices, label } of fields) {
    const value = input[key]
    const valid = choices ? Number.isInteger(value) && value >= 0 && value < choices.length : typeof value === 'boolean'
    if (!Object.hasOwn(input, key) || !valid) throw new Error(label + ' 설정을 읽을 수 없습니다.')
    result[key] = value
  }
  return result
}

export function setStyle(input) {
  const expected = checkedStyle(input)
  return (_tree, score, views) => {
    if (!views || views[stylePath] === null) throw new Error('이 GP에서 편집할 스타일 파일을 구별할 수 없습니다.')
    const original = notationStyle(score)
    const changes = new Map()
    for (const { key, edit } of fields)
      if (expected[key] !== original[key]) edit(changes, expected[key])
    if (!changes.size) throw new Error('바뀐 스타일 설정이 없습니다.')
    views[stylePath] = patchStyle(views[stylePath], changes, stored)
    return next => {
      const after = notationStyle(next.score)
      for (const { key, label } of fields) if (after[key] !== expected[key])
        throw new Error('다시 연 악보에서 ' + label + ' 설정이 달라져 편집을 취소했습니다.')
    }
  }
}
