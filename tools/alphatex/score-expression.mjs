import { interpretation } from './score-interpretation.mjs'

// Playback adjustments travel with a Studio copy, independently of GPIF
// note values. A fresh alphaTab parse creates a new object for every note.
export const expressionPath = 'Content/MascStudioPerformance.json'
export const defaultNoteSound = Object.freeze({ duration: 100, offset: 0, db: 0 })
export const noteSoundLimits = Object.freeze({ duration: [25, 1200], offset: [-960, 960], db: [-15, 15] })
export const isNeutralSound = ({ duration, offset, db }) =>
  duration === defaultNoteSound.duration && offset === defaultNoteSound.offset && db === defaultNoteSound.db

const integer = (value, lo, hi) => Number.isInteger(value) && value >= lo && value <= hi
const midiValue = value => integer(value, 0, 127)

export function noteSound(value) {
  if (!value || !Object.entries(noteSoundLimits).every(([key, [min, max]]) => integer(value[key], min, max)))
    throw new Error('발음 길이(25~1200%), 시작(-960~960틱)과 세기(-15~15 dB)는 범위 안의 정수로 입력하세요.')
  return { duration: value.duration, offset: value.offset, db: value.db }
}

export function soundExclusion(engine, note) {
  if (note.beat.voice.bar.simileMark) return '앞 마디 반복'
  if (note.beat.deadSlapped) return '데드 슬랩'
  if (note.beat.graceType) return '꾸밈음'
  if (note.isTieDestination) return '붙임줄 도착음'
  if (note.slideOrigin && note.slideOrigin.slideOutType === engine.model.SlideOutType.Legato)
    return '레가토 슬라이드 도착음'
  if (note.beat.brushType) return '브러시·아르페지오'
  return ''
}

export function drumSetting(value) {
  if (typeof value?.mono !== 'boolean' || !Array.isArray(value.rows))
    throw new Error('드럼 믹스의 모노 설정과 악기 목록을 확인하세요.')
  const keys = new Set()
  const rows = value.rows.map(row => {
    if (!midiValue(row?.key) || !midiValue(row.volume) || !integer(row.pan, -64, 63) ||
        typeof row.mute !== 'boolean' || typeof row.solo !== 'boolean')
      throw new Error('드럼 악기 번호, 음량, 좌우와 음소거·독주 값을 확인하세요.')
    if (keys.has(row.key)) throw new Error('같은 드럼 악기의 설정이 두 번 들어 있습니다.')
    keys.add(row.key)
    const { key, volume, pan, mute, solo } = row
    return { key, volume, pan, mute, solo }
  })
  return { mono: value.mono, rows }
}

export function decodeExpression(bytes) {
  if (bytes === undefined) return undefined
  return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes))
}

export function scoreExpression(engine, score, value = { notes: [], drums: [] }) {
  if (!Array.isArray(value?.notes) || !Array.isArray(value.drums) ||
      (value.tracks !== undefined && !Array.isArray(value.tracks)))
    throw new Error('Studio의 음표 발음과 드럼 믹스를 읽지 못했습니다.')
  const sounds = new Map(), kits = new Map(), styles = new Map()
  const staves = value.notes.length ? score.tracks.flatMap(track => track.staves) : []
  const notes = value.notes.map(row => {
    if (!row || ![row.staff, row.bar, row.voice, row.beat, row.note].every(n => Number.isSafeInteger(n) && n >= 0))
      throw new Error('발음을 바꿀 음표의 위치를 확인하세요.')
    const { staff, bar, voice, beat, note } = row
    const written = staves[staff]?.bars[bar]?.voices[voice]?.beats[beat]?.notes[note]
    if (!written || sounds.has(written)) throw new Error('발음에 해당하는 음표가 없거나 중복됐습니다.')
    const reason = soundExclusion(engine, written)
    if (reason) throw new Error((bar + 1) + '마디의 ' + reason + '은 발음을 따로 지정할 수 없습니다. 발음 설정을 먼저 초기화하세요.')
    const setting = noteSound(row)
    sounds.set(written, setting)
    return { staff, bar, voice, beat, note, ...setting }
  })
  const drums = value.drums.map(row => {
    if (!integer(row?.track, 0, score.tracks.length - 1) ||
        !score.tracks[row.track].staves.some(staff => staff.isPercussion) || kits.has(row.track))
      throw new Error('드럼 믹스의 타악기 트랙이 없거나 중복됐습니다.')
    const setting = drumSetting(row)
    kits.set(row.track, setting)
    return { track: row.track, ...setting }
  })
  const tracks = (value.tracks ?? []).map(row => {
    if (!integer(row?.track, 0, score.tracks.length - 1) ||
        score.tracks[row.track].staves.some(staff => staff.isPercussion) || styles.has(row.track))
      throw new Error('연주 설정을 적용할 일반 악기 트랙이 없거나 중복됐습니다.')
    const setting = interpretation(row)
    styles.set(row.track, setting)
    return { track: row.track, ...setting }
  })
  return { sounds, kits, styles, rows: { notes, drums, tracks } }
}
