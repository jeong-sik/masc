import { channelValue } from './score-mix.mjs'
import { ticksPerQuarter } from './score-performance.mjs'
import { ordinaryRests } from './studio-web/gp-capacity.mjs'
import { writtenDuration } from './studio-web/gp-beat-check.mjs'
import { integer } from './studio-web/gp-tree.mjs'

const midiMax = 127
const gpFrets = 24
const maxMask = 255
const stripSteps = 16
const slot = n => Math.round(n * stripSteps / midiMax)
const label = source => source.kind === 'guitar' ? '기타' : '베이스'

function instrument(guitar, part, warn) {
  const where = label(part.source) + ' 악기'
  const index = integer(guitar.number, 0, 7, where + ' 번호')
  const name = guitar.name || where + ' ' + (index + 1)
  const { program, capo, tuning, notationOffset, volume, pan } = guitar
  integer(program, 0, midiMax, name + ' MIDI 악기 번호')
  integer(capo, 0, 12, name + ' 카포')
  integer(notationOffset, -12, 12, name + ' 기보 이조')
  integer(tuning.length, 3, 7, name + ' 줄 수')
  for (const pitch of tuning) integer(pitch, 0, midiMax - capo, name + ' 개방현')
  integer(volume, 0, midiMax, name + ' 음량')
  integer(pan, 0, midiMax, name + ' 좌우')
  if (channelValue(slot(volume)) !== volume || channelValue(slot(pan)) !== pan)
    warn('strip', 'GP 음량과 좌우 위치는 0~16 단계 중 가까운 값으로 옮겼습니다.')
  return { name, program, capo, tuning, tuningName: guitar.tuningName, notationOffset, volume: slot(volume), balance: slot(pan),
    mask: 1 << index, layout: part.layout, voices: 1, clefs: [], bars: part.bars.map(() => [[], []]) }
}

// Guitar In changes survive a system break. A zero staff mask can carry
// a separate rhythm-slash change and does not cancel a previous assignment.
function routes(source, tracks, warn) {
  const valid = tracks.reduce((value, t) => value | t.mask, 0)
  const lanes = new Map()
  for (const point of source.guitarIns) {
    const { system, staff, position, mask } = point
    const where = label(source) + ' 악기 배정'
    integer(system, 0, source.systems.length - 1, where + ' 단 번호')
    integer(staff, 0, source.systems[system].staves.length - 1, where + ' 보표 번호')
    integer(position, 0, 255, where + ' 칸')
    integer(mask, 0, maxMask, where)
    if (!mask) continue
    if (mask & ~valid) throw new Error(where + '에 없는 악기 번호가 있습니다.')
    if (!lanes.has(staff)) lanes.set(staff, [])
    lanes.get(staff).push(point)
  }
  for (const lane of lanes.values()) {
    lane.sort((a, b) => a.system - b.system || a.position - b.position)
    if (lane.some((p, i) => i && p.system === lane[i - 1].system && p.position === lane[i - 1].position))
      throw new Error(label(source) + '의 같은 보표와 칸에 악기 배정이 겹칩니다.')
  }
  return row => {
    const lane = lanes.get(row.staff) ?? []
    let low = 0, high = lane.length
    while (low < high) {
      const mid = Math.floor((low + high) / 2), p = lane[mid]
      if (p.system < row.system || p.system === row.system && p.position <= row.beat.position) low = mid + 1
      else high = mid
    }
    const point = lane[low - 1]
    if (point) return tracks.filter(t => t.mask & point.mask)
    if (tracks.length !== 1 || source.systems[row.system].staves.length !== 1)
      throw new Error(row.where + '에 연주할 악기가 지정되지 않았습니다.')
    warn('route', row.where + '부터 악기 배정이 없는 단일 보표에는 유일한 악기를 연결했습니다.')
    return tracks
  }
}

function silence(ticks, where) {
  const rests = ordinaryRests([BigInt(ticks), BigInt(ticksPerQuarter)])
  if (!rests) throw new Error(where + '의 빈 시간을 GP 쉼표로 정확히 옮길 수 없습니다.')
  return rests.map(r => ({ duration: writtenDuration(r.duration), dots: r.dots, notes: [], where }))
}

function fill(entries, master, where, index, warn) {
  if (!entries.length && master.length === master.capacity) return [{ duration: 1, dots: 0, notes: [], where }]
  const beats = []
  let cursor = 0
  function rest(until) {
    if (until < cursor) throw new Error(where + '에서 같은 악기의 같은 성부에 박이 겹칩니다.')
    if (until === cursor) return
    beats.push(...silence(until - cursor, where))
    if (entries.length && (index || until !== master.length || master.used === master.capacity))
      warn('silence', where + ' 등 성부에 비어 있는 시간을 쉼표로 채웠습니다.')
  }
  for (const { beat, tick, ticks, where: at } of entries.sort((a, b) => a.tick - b.tick)) {
    rest(tick)
    beats.push({ ...beat, tick, ticks, where: at })
    cursor = tick + ticks
  }
  rest(master.length)
  // A lone whole rest in GP takes the full time signature, even with
  // dots. A silent pickup must measure exactly as long as the active part.
  if (beats.length === 1 && beats[0].duration === 1 && !beats[0].notes.length && master.length !== master.capacity) {
    const half = { ...beats[0], duration: 2, ticks: master.length / 2 }
    return [{ ...half, tick: 0 }, { ...half, tick: half.ticks }]
  }
  return beats
}

function checkStrings(track, { beat, strings, where }, warn) {
  if (track.tuning.length !== strings) throw new Error(where + '의 줄 수가 ' + track.name + '의 조율과 다릅니다.')
  const used = new Set()
  for (const { string, fret } of beat.notes) {
    integer(string, 0, strings - 1, where + ' 줄 번호')
    if (used.has(string)) throw new Error(where + '에서 같은 줄에 두 음이 있습니다.')
    used.add(string)
    integer(fret, 0, 29, where + ' 프렛')
    const fromNut = track.capo + fret
    if (fromNut + track.tuning[string] > midiMax) throw new Error(where + '의 실음이 MIDI 음역을 넘습니다.')
    if (fromNut > gpFrets) warn('frets', where + ' 등 24프렛을 넘는 운지는 보존하지만 GP 사본의 지판 범위를 벗어납니다.')
  }
}

export function powerTabParts({ parts, masters }, reserve, warn) {
  const result = []
  for (const part of parts) {
    const { source } = part
    if (!source.guitars.length || source.guitars.length > 8 ||
        new Set(source.guitars.map(g => g.number)).size !== source.guitars.length)
      throw new Error(label(source) + ' 악보의 악기 수와 번호를 확인하세요.')
    const tracks = source.guitars.map(g => instrument(g, part, warn))
    const at = routes(source, tracks, warn)
    for (const [index, bar] of part.bars.entries()) for (const row of bar.rows) {
      for (const track of at(row)) {
        checkStrings(track, row, warn)
        const { clef } = source.systems[row.system].staves[row.staff]
        if (clef !== undefined) {
          if (!['treble', 'bass'].includes(clef) || track.clefs[index] && track.clefs[index] !== clef)
            throw new Error(row.where + '의 음자리표를 ' + track.name + '에 지정할 수 없습니다.')
          track.clefs[index] = clef
        }
        reserve({ notes: row.beat.notes.length })
        track.bars[index][row.voice].push(row)
        track.voices = Math.max(track.voices, row.voice + 1)
      }
    }
    for (const track of tracks) {
      for (const [i, row] of part.bars.entries()) {
        const staves = source.systems[row.system].staves
        const single = tracks.length === 1 && staves.length === 1
        track.clefs[i] ??= (single ? staves[0].clef : undefined) ?? track.clefs[i - 1] ??
          (source.kind === 'bass' ? 'bass' : 'treble')
      }
      track.bars = track.bars.map((lines, i) => {
        const measure = lines.slice(0, track.voices).map((rows, voice) => {
          if (!rows.length && (voice === 1 || lines[1].length)) return []
          const where = track.name + ' ' + (i + 1) + '마디 ' + (voice + 1) + '성부'
          return fill(rows, masters[i], where, i, warn)
        })
        // The timing pass already accounted for one beat per bar.
        reserve({ beats: measure.reduce((sum, line) => sum + line.length, 0) - 1 })
        return measure
      })
      result.push(track)
    }
  }
  return result
}
