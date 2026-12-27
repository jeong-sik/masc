import { chordNamed, scaleOf, tonics } from './harmony.mjs'
import { simileReference } from './gp-range-structure.mjs'
import { one, textOf } from './gp-tree.mjs'

// alphaTab's SimileMark enum in GPIF order. Resolve a chain only once,
// separately for each staff, without following score playback repeats.
const marks = ['None', 'Simple', 'FirstOfDouble', 'SecondOfDouble']
export function soundingBars(staff) {
  const played = []
  for (const [index, bar] of staff.bars.entries()) {
    const link = simileReference(index, marks[bar.simileMark])
    if (!link) {
      played.push(bar)
      continue
    }
    const where = (staff.track.index + 1) + '번 트랙 ' + (staff.index + 1) + '번 보표 ' + (index + 1) + '마디'
    if (link.partner !== undefined && marks[staff.bars[link.partner]?.simileMark] !== link.partnerMark)
      throw new Error(where + '의 두 마디 반복 기호가 짝을 이루지 않습니다.')
    const source = played[link.source]
    if (!source) throw new Error(where + '에서 반복할 원래 마디를 찾을 수 없습니다.')
    if (source.masterBar.calculateDuration() !== bar.masterBar.calculateDuration())
      throw new Error(where + '와 반복할 원래 마디의 길이가 다릅니다.')
    played.push(source)
  }
  return played
}

// The master stores the concert key. The per-staff key in alphaTab has
// already been transposed for the player's part. Derive the signatures
// from the same note spellings used on the Studio fretboard.
const signatures = new Map(['major', 'minor'].map(scale => {
  const keys = new Map()
  for (const tonic of tonics) {
    const key = Object.freeze({ tonic, scale })
    const fifths = scaleOf(key).notes.reduce((sum, note) => sum + note.delta, 0)
    if (Math.abs(fifths) <= 7) keys.set(fifths, key)
  }
  return [scale, keys]
}))

function concertKey(master, notices) {
  const mark = one(master, 'Key')
  if (!mark) return null
  const mode = textOf(mark, 'Mode').trim().toLowerCase()
  const count = textOf(mark, 'AccidentalCount').trim()
  const key = /^[+-]?\d+$/u.test(count) && signatures.get(mode)?.get(Number(count))
  if (!key) {
    notices.push('GP 조표의 장단조와 올림표·내림표 수를 확인하세요.')
    return null
  }
  // GP writes C major even if no key has been chosen. A minor at zero
  // accidentals, in contrast, is an explicit mode.
  return key.scale === 'major' && key.tonic === 'C' ? null : key
}

const charts = new WeakMap()
function chart({ tree, score }, bars) {
  const cached = charts.get(score)
  if (cached?.bars === bars) return cached.points
  const rows = bars.map(({ index, tick, end }) => {
    const notices = []
    const key = concertKey(tree.masters[index], notices)
    return { tick, end, key, notices, changes: new Map([[tick, []]]) }
  })
  for (const track of score.tracks) for (const staff of track.staves) {
    if (staff.isPercussion) continue
    for (const [index, source] of soundingBars(staff).entries()) {
      const row = rows[index]
      for (const voice of source.voices) for (const beat of voice.beats) {
        if (beat.graceType || !beat.chordId) continue
        const tick = row.tick + beat.displayStart
        if (!Number.isSafeInteger(tick) || tick < row.tick || tick >= row.end) {
          row.notices.push((index + 1) + '마디의 기보 범위를 벗어난 코드가 있습니다.')
          continue
        }
        const name = beat.chord?.name?.trim() ?? ''
        const normalized = name.replaceAll('♭', 'b').replaceAll('♯', '#').split('/').map(part => part.trim()).join('/')
        const chord = chordNamed(normalized)
        if (!row.changes.has(tick)) row.changes.set(tick, [])
        row.changes.get(tick).push({ staff, voice: voice.index, name, chord })
      }
    }
  }
  // A symbol lasts until the next chord in the same staff or the end
  // of the bar. Do not invent a chord for an unmarked following bar.
  const points = []
  for (const { key, notices, changes, end } of rows) {
    let active = []
    const sorted = [...changes].sort(([a], [b]) => a - b)
    for (const [i, [startTick, group]] of sorted.entries()) {
      const changed = new Set(group.map(item => item.staff))
      active = active.filter(item => !changed.has(item.staff)).concat(group)
      const previous = points.at(-1), endTick = sorted[i + 1]?.[0] ?? end
      if (!active.length && !notices.length && previous && previous.key === key &&
          !previous.active.length && !previous.notices.length)
        previous.endTick = endTick
      else points.push({ startTick, endTick, key, notices, active })
    }
  }
  charts.set(score, { bars, points })
  return points
}

const origin = ({ staff, voice }) => (staff.track.index + 1) + '번 트랙 ' +
  (staff.index + 1) + '번 보표 ' + (voice + 1) + '성부'
const symbol = item => item.chord?.symbol ?? item.name

function chordAt(active, pos, notices) {
  if (!active.length) return null
  const track = active.filter(item => item.staff.track.index === pos.track)
  const local = track.filter(item => item.staff.index === pos.staff)
  const voice = local.find(item => item.voice === pos.voice)
  const peers = voice ? [voice] : local.length ? local : track.length ? track : active
  if (notices && new Set(active.map(symbol)).size > 1)
    notices.push('GP 코드가 다릅니다. ' + active.map(item => origin(item) + ' ' + symbol(item)).join(' · '))
  if (new Set(peers.map(symbol)).size > 1) {
    notices?.push('한 코드를 고를 수 없어 이 표기는 분석에서 제외했습니다.')
    return null
  }
  const item = peers[0]
  if (!item.chord) {
    notices?.push(origin(item) + '의 GP 코드 이름을 해석하지 못했습니다. ' + item.name)
    return null
  }
  if (!voice) notices?.push('GP 코드 ' + item.chord.symbol + ' · ' + origin(item))
  return item.chord
}

const keyName = key => key.tonic + ' ' + key.scale

// Keep the selected staff and voice local to this cursor. Neither the
// Studio sections nor the GP document are modified when moving around.
export function writtenHarmony(current, pos, bars) {
  const points = chart(current, bars)
  return (range, at, selected, heard) => {
    const here = points.findLast(point => point.startTick <= at)
    if (!here || at >= here.endTick) return null
    const notices = [...here.notices]
    const chord = chordAt(here.active, pos, notices), key = here.key
    if (selected?.chord && chord && selected.chord !== chord.symbol)
      notices.push('Studio 지정 코드 ' + selected.chord + ' 우선 · GP 코드 ' + chord.symbol)
    if (chord && heard && heard.notes.some(note => !chord.notes.some(other => other.pc === note.pc)))
      notices.push('GP 코드 ' + chord.symbol + ' 우선 · 동시에 울리는 음은 ' + heard.symbol + ' 구성음입니다.')
    if (selected && key && keyName(selected) !== keyName(key))
      notices.push('Studio 지정 음계 ' + keyName(selected) + ' 우선 · GP 조표 ' + keyName(key))
    const mixed = points.some(point => point !== here && point.startTick < range.endTick && point.endTick > range.startTick &&
      (!selected && point.key !== key || !selected?.chord && chordAt(point.active, pos)?.symbol !== chord?.symbol))
    if (mixed) notices.push('선택한 구간에서 GP 코드나 조표가 바뀝니다. 현재 박을 기준으로 표시합니다.')
    if (!chord && !key && !notices.length && here.startTick <= range.startTick && here.endTick >= range.endTick) return null
    return { chord, key, notices, mixed, startTick: here.startTick, endTick: here.endTick }
  }
}
