import { ticksPerQuarter } from './score-performance.mjs'
import { integer } from './studio-web/gp-tree.mjs'

const whole = 4 * ticksPerQuarter
const figures = new Set([1, 2, 4, 8, 16, 32, 64])
const dots = [1, 3 / 2, 7 / 4]
const defaultTempo = 120
const column = (n, where) => integer(n, 0, 255, where + ' 기보 칸')
const names = { guitar: '기타', bass: '베이스' }

function measure(mark, index, offset, source) {
  const where = names[source.kind] + ' ' + (offset + index + 1) + '마디'
  column(mark.position, where)
  integer(mark.numerator, 1, 255, where + ' 박자표 분자')
  if (!figures.has(mark.denominator)) throw new Error(where + '의 박자표 분모를 확인하세요.')
  integer(mark.keySignature, -7, 7, where + ' 조표')
  if (typeof mark.minor !== 'boolean' || typeof mark.repeatStart !== 'boolean')
    throw new Error(where + '의 장단조와 도돌이표 시작을 확인하세요.')
  if (mark.repeatCount !== 0) integer(mark.repeatCount, 2, 24, where + ' 반복 횟수')
  return { ...mark, where, capacity: whole * mark.numerator / mark.denominator,
    rows: [], columns: new Map(), tempos: new Map(), used: 0 }
}

function containing(bars, position) {
  column(position, bars[0].where)
  const bar = bars.findLast(b => b.position <= position)
  if (!bar) throw new Error(bars[0].where + '의 시작선보다 앞에 박이나 빠르기가 있습니다.')
  return bar
}

function link(line, bar) {
  let group, previous
  for (const row of line) {
    const { beat, where } = row
    if (!figures.has(beat.duration) || !Number.isInteger(beat.dots) || !dots[beat.dots])
      throw new Error(where + '의 음가와 점 개수를 확인하세요.')
    if (!Array.isArray(beat.notes) || beat.rest !== (beat.notes.length === 0))
      throw new Error(where + '의 쉼표와 음표를 구분할 수 없습니다.')
    const fullRest = line.length === 1 && beat.rest && beat.duration === 1 && !beat.dots && !beat.tuplet
    let ticks = fullRest ? bar.capacity : whole / beat.duration * dots[beat.dots]
    const tuple = beat.tuplet
    if (tuple) {
      const { actual, normal } = tuple
      integer(actual, 2, 64, where + ' 잇단음 개수')
      integer(normal, 1, 64, where + ' 잇단음 기준')
      if (tuple.group === 'start' && !group) group = tuple
      else if (!group || !['middle', 'end'].includes(tuple.group) ||
          group.actual !== actual || group.normal !== normal)
        throw new Error(where + '에서 잇단음 묶음이 맞지 않습니다.')
      if (tuple.group === 'end') group = null
      ticks = ticks * normal / actual
    } else if (group) throw new Error(where + '에서 잇단음이 끊깁니다.')
    if (!Number.isSafeInteger(ticks)) throw new Error(where + '의 잇단음 길이를 GP 틱으로 정확히 쓸 수 없습니다.')
    row.ticks = ticks
    // A column means "together", not a distance in ticks. Each pair of
    // neighboring attacks in a voice fixes the distance between two columns.
    const point = bar.columns.get(beat.position) ?? { edges: [], position: beat.position }
    bar.columns.set(beat.position, point)
    if (previous) {
      const prior = bar.columns.get(previous.beat.position)
      prior.edges.push([point, previous.ticks])
      point.edges.push([prior, -previous.ticks])
    }
    previous = row
    bar.rows.push(row)
  }
  if (group) throw new Error(bar.where + '에서 잇단음 묶음이 끝나지 않습니다.')
}

function align(bar) {
  const ordered = [...bar.columns.values()].sort((a, b) => a.position - b.position)
  if (!ordered.length) return
  const queue = [ordered[0]]
  ordered[0].tick = 0
  for (const from of queue) for (const [to, delta] of from.edges) {
    const tick = from.tick + delta
    if (to.tick === undefined) {
      to.tick = tick
      queue.push(to)
    } else if (to.tick !== tick) throw new Error(bar.where + '의 같은 칸에 서로 다른 시각의 박이 있습니다.')
  }
  let prior = -1
  for (const point of ordered) {
    if (!(point.tick > prior)) throw new Error(bar.where + ' ' + (point.position + 1) + '번째 칸의 성부 시작 시각을 확인하세요.')
    prior = point.tick
  }
  for (const row of bar.rows) {
    row.tick = bar.columns.get(row.beat.position).tick
    bar.used = Math.max(bar.used, row.tick + row.ticks)
    if (bar.used > bar.capacity) throw new Error(row.where + '에서 음가가 마디 길이를 넘습니다.')
  }
}

function appendSystem(all, source, system) {
  const { bars, staves } = source.systems[system]
  const where = names[source.kind] + ' ' + (system + 1) + '단'
  if (!bars.length || !staves.length) throw new Error(where + '에 마디와 보표가 필요합니다.')
  const batch = bars.map((mark, index) => measure(mark, index, all.length, source))
  if (batch.some((bar, i) => i && bar.position <= batch[i - 1].position))
    throw new Error(where + '에서 마디선이 겹치거나 순서가 바뀌었습니다.')
  for (const [staff, { voices, strings }] of staves.entries()) {
    if (voices.length !== 2) throw new Error(where + '의 두 성부를 확인하세요.')
    for (const [voice, beats] of voices.entries()) {
      const lines = new Map()
      let last = -1
      for (const beat of beats) {
        const bar = containing(batch, beat.position)
        const at = bar.where + ' ' + (staff + 1) + '번 보표 ' + (voice + 1) + '성부 ' + (beat.position + 1) + '번째 칸'
        if (beat.position <= last) throw new Error(at + '에서 박이 겹치거나 순서가 바뀌었습니다.')
        last = beat.position
        if (!lines.has(bar)) lines.set(bar, [])
        lines.get(bar).push({ system, staff, voice, strings, beat, where: at })
      }
      for (const [bar, line] of lines) link(line, bar)
    }
  }
  for (const bar of batch) {
    bar.system = system
    align(bar)
  }
  all.push(...batch)
  return batch
}

function tempo(bar, tick, bpm, description = '') {
  const previous = bar.tempos.get(tick)
  if (previous && previous.bpm !== bpm) throw new Error(bar.where + '의 같은 박에 빠르기가 겹칩니다.')
  const labels = new Set([previous?.description, description].filter(Boolean))
  bar.tempos.set(tick, { bpm, description: [...labels].join(' / ') })
}

function part(source) {
  const bars = []
  const systems = source.systems.map((_, i) => appendSystem(bars, source, i))
  for (const change of source.tempos) {
    integer(change.system, 0, systems.length - 1, names[source.kind] + ' 빠르기 단 번호')
    const bar = containing(systems[change.system], change.position)
    const tick = change.position === bar.position ? 0 : bar.columns.get(change.position)?.tick
    if (tick === undefined) throw new Error(bar.where + '의 빠르기 표시에 해당하는 박이 없습니다.')
    tempo(bar, tick, integer(change.bpm, 4, 999, bar.where + ' 4분음표 기준 빠르기'), change.description)
  }
  return { source, bars, layout: systems.map(group => group.length) }
}

function merge(a, b, warn) {
  if (['numerator', 'denominator', 'keySignature', 'minor', 'repeatCount', 'repeatStart'].some(k => a[k] !== b[k]))
    throw new Error(a.where + '와 ' + b.where + '의 박자표·조표 또는 도돌이표가 다릅니다.')
  for (const [tick, { bpm, description }] of b.tempos) tempo(a, tick, bpm, description)
  a.used = Math.max(a.used, b.used)
  if (!a.section) a.section = b.section
  else if (b.section && (a.section.letter !== b.section.letter || a.section.description !== b.section.description))
    warn('section', a.where + '부터 구간 이름이 다른 마디에는 기타의 구간 이름을 표시합니다.')
}

function firstMeasure(bar, choice, warn) {
  if (choice !== undefined && choice !== 'pickup' && choice !== 'full')
    throw new Error('첫 마디를 못갖춘마디나 온마디로 선택하세요.')
  if (!bar.used || bar.used === bar.capacity) {
    if (choice !== undefined)
      throw new Error('첫 마디가 비었거나 이미 차 있습니다. 첫 마디 길이를 지정하지 마세요.')
    return
  }
  if (choice === undefined)
    throw Object.assign(new Error('1마디의 음가가 ' + bar.numerator + '/' + bar.denominator +
      '박자보다 짧습니다. 못갖춘마디로 쓰거나 끝에 쉼표를 넣으세요.'),
    { code: 'PTB_FIRST_BAR', usedTicks: bar.used, fullTicks: bar.capacity })
  if (choice === 'pickup') bar.length = bar.used
  warn('first', choice === 'pickup' ? '1마디를 못갖춘마디로 옮겼습니다.' : '1마디 끝에 쉼표를 넣어 온마디로 옮겼습니다.')
}

export function powerTabTiming(document, firstBar, warn, reserve) {
  if (document.scores.length !== 2 || document.scores[0].kind !== 'guitar' || document.scores[1].kind !== 'bass')
    throw new Error('PowerTab의 기타와 베이스 악보를 확인하세요.')
  const active = document.scores.filter(s => s.systems.length)
  if (!active.length) throw new Error('PowerTab 악보에 마디가 없습니다.')
  const count = s => s.systems.reduce((n, system) => n + system.bars.length, 0)
  const total = count(active[0])
  if (active.length > 1 && total !== count(active[1])) throw new Error('기타와 베이스 악보의 마디 수가 다릅니다.')
  // Even an entirely silent score expands to a master and a bar per
  // instrument. Check their minimum GPIF size before building a timing graph.
  const bars = total * active.reduce((n, s) => n + s.guitars.length, 0)
  reserve({ masters: total, bars, beats: bars })
  const parts = active.map(part)
  const masters = parts[0].bars
  if (parts.length > 1) {
    const other = parts[1].bars
    for (const [i, bar] of masters.entries()) merge(bar, other[i], warn)
  }
  let open = false
  for (const bar of masters) {
    if (bar.repeatStart && open) throw new Error(bar.where + '에 겹친 도돌이표가 있습니다.')
    if (bar.repeatStart) open = true
    if (bar.repeatCount) open = false
    bar.length = bar.capacity
  }
  if (open) throw new Error('도돌이표가 끝나는 마디를 찾을 수 없습니다.')
  if (!masters[0].tempos.has(0)) tempo(masters[0], 0, defaultTempo)
  firstMeasure(masters[0], firstBar, warn)
  return { parts, masters }
}
