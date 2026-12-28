import { addRational, cmpRational, reduceRational, subRational } from '../exact-time.mjs'
import { ordinaryRests, planRests, writtenCapacity } from './gp-capacity.mjs'
import { checkFollowingSimile, checkRhythm, fileReference, inspectNote, writtenDuration } from './gp-beat-check.mjs'
import { noteLinks, problem } from './gp-transpose-fingering.mjs'
import { selectedStaff } from './gp-transpose-instrument.mjs'
import { gpPlace, integer, one, refs, textOf } from './gp-tree.mjs'
import { quarterLength } from './musicxml-note.mjs'

export const lengthOf = beat => quarterLength(beat).map(BigInt)
const model = ({ duration, dots = 0, numerator = 1, denominator = 1 }) => ({
  duration: writtenDuration(duration), dots, hasTuplet: numerator !== denominator,
  tupletNumerator: numerator, tupletDenominator: denominator,
})

// The model inserts an unwritten quarter in an empty voice. Keep explicit
// rests, including a whole rest whose length is the original time signature.
function readBar(tree, score, pos, sources, zone, graceType) {
  const { bar, measure, line, master } = gpPlace(tree, score, pos)
  const meter = writtenCapacity(score, pos)
  if (!measure || !bar || meter.status === 'invalid' || meter.status === 'simile')
    problem({ pos }, meter.reason || '보표와 마디를 확인하세요.')
  // Keep the source voice out of reflow. In particular a pickup can have
  // different lengths in different voices, with one downbeat for them all.
  if (bar.masterBar.isAnacrusis || bar.masterBar.isFreeTime) {
    if (bar.simileMark) problem({ pos }, '앞 마디 반복 기호가 있는 마디를 확인하세요.')
    return { pos, fixed: true, parts: [] }
  }
  if (one(master, 'Fermatas')?.childElementCount) problem({ pos }, '늘임표가 있는 마디의 박은 옮길 수 없습니다.')
  const capacity = reduceRational(BigInt(meter.numerator * 4), BigInt(meter.denominator))
  const ids = refs(line, 'Beats').filter(id => id !== '-1')
  const voice = bar.voices[pos.voice]
  const beats = !voice || voice.isEmpty ? [] : voice.beats
  if (ids.length !== beats.length) problem({ pos }, '파일과 악보의 박 수가 다릅니다.')
  let ornaments = []
  for (const [i, beat] of beats.entries()) {
    const id = ids[i], pulse = tree.row('Beats', id)
    const heads = refs(pulse, 'Notes').filter(n => n !== '-1').map(n => tree.row('Notes', n))
    const rhythm = tree.at(pulse, 'Rhythms', 0)
    const source = { pos: { ...pos, beat: i }, beat, id, pulse, heads, rhythm, parts: [], zone }
    if (!rhythm || heads.length !== beat.notes.length || fileReference(pulse, one(pulse, 'Rhythm')) || fileReference(rhythm))
      problem(source, '박의 음표와 길이를 확인할 수 없습니다.')
    checkRhythm(source)
    const mark = one(pulse, 'GraceNotes')
    if (mark || beat.graceType) {
      if (!mark || !['BeforeBeat', 'OnBeat'].includes(mark.textContent) ||
          beat.graceType !== graceType[mark.textContent] || !beat.notes.length)
        problem(source, '박 앞이나 박 위에 붙인 꾸밈음을 확인하세요.')
      if (ornaments.length && beat.graceType !== ornaments[0].beat.graceType)
        problem(source, '연속된 꾸밈음의 위치를 박 앞이나 박 위로 통일하세요.')
      ornaments.push(source)
    } else if (ornaments.length) {
      if (!beat.notes.length) problem(source, '꾸밈음 뒤에는 본음이 필요합니다.')
      source.ornaments = ornaments
      ornaments = []
    }
    if (beat.isLegatoOrigin || beat.isLegatoDestination || one(pulse, 'Legato'))
      problem(source, '레가토로 연결된 박을 먼저 분리하세요.')
    heads.forEach((head, j) => inspectNote(beat.notes[j], head, source))
    sources.push(source)
  }
  if (ornaments.length) problem(ornaments[0], '같은 마디에 꾸밈음의 본음을 넣으세요.')
  return { pos, capacity, remaining: capacity, zone, ids, parts: [] }
}

function jump(tree, score, index) {
  const from = score.masterBars[index - 1], to = score.masterBars[index]
  const directions = one(tree.masters[index - 1], 'Directions')
  return from.isRepeatEnd || to?.isRepeatStart || from.alternateEndings !== (to?.alternateEndings ?? 0)
    || one(directions, 'Jump') || textOf(directions, 'Target') === 'Fine'
    || one(one(tree.masters[index], 'Directions'), 'Target')
}

function checkConnections(sources, first, last) {
  const selected = new Set(sources.map(s => s.beat))
  for (const source of sources) for (const head of source.beat.notes) {
    for (const key of noteLinks) {
      const linked = head[key]?.beat
      if (!linked || selected.has(linked)) continue
      const bar = linked.voice.bar.index
      if (first <= bar && bar <= last)
        problem(source, '못갖춘마디나 자유 박자에 걸친 붙임줄 또는 연결 주법이 있습니다. 연결된 마디를 빼고 선택하세요.')
      problem(source, '붙임줄이나 연결 주법의 양쪽 음을 함께 선택하세요.')
    }
  }
}

// Work in quarters throughout. Subdivide a tuplet in its own written
// units, so two tied 16ths in 7:4 still occupy exactly 2/7 of a quarter.
function divide(source, amount, previous) {
  const beat = source.beat
  if (!beat.hasTuplet) {
    const values = ordinaryRests(amount)
    if (values) return values
  }
  const context = beat.hasTuplet ? beat : previous
  if (context?.hasTuplet) {
    const numerator = context.tupletNumerator, denominator = context.tupletDenominator
    const written = [amount[0] * BigInt(numerator), amount[1] * BigInt(denominator)]
    const values = ordinaryRests(written)
    if (values) return values.map(value => ({ ...value, numerator, denominator }))
  }
  problem(source, '경계를 넘는 음가를 정확히 나눌 수 없습니다. 잇단음표와 점을 확인하세요.')
}

function place(row, source, amount, entire) {
  if (source.zone !== row.zone)
    problem(source, '도돌이표나 이동 기호를 넘어 박을 옮길 수 없습니다.')
  const keep = entire && (!source.beat.isFullBarRest || cmpRational(amount, row.capacity) === 0)
  const previous = row.parts.at(-1) ?? source.parts.at(-1)
  const values = keep ? [null] : divide(source, amount, previous?.beat)
  const after = subRational(row.remaining, amount)
  // The principal beat, not the grace's printed note value, consumes
  // metrical time. Defer placement until its first fragment has a home.
  if (source.ornaments && !source.parts.length) for (const grace of source.ornaments) {
    const part = { source: grace, beat: grace.beat, length: [0n, 1n], index: 0 }
    row.parts.push(part)
    grace.parts.push(part)
  }
  for (const value of values) {
    const beat = value ? model(value) : source.beat
    const part = { source, value, beat, length: lengthOf(beat), index: source.parts.length }
    row.parts.push(part)
    source.parts.push(part)
    row.remaining = subRational(row.remaining, part.length)
  }
  if (cmpRational(row.remaining, after) !== 0) problem(source, '나눈 음표의 길이가 원래 길이와 다릅니다.')
}

function complete(row) {
  if (row.remaining[0] === 0n) return
  const rests = planRests(row.parts.map(p => p.beat), row.remaining)
  if (!rests) problem(row, '남는 시간을 정확한 쉼표로 채울 수 없습니다.')
  for (const value of rests) {
    const beat = model(value)
    row.parts.push({ value, beat, length: row.parts.length ? lengthOf(beat) : row.capacity })
  }
}

// These rows are mandatory even with one-byte ids and no formatting.
// A long chord in a short meter can produce many copies of every note.
// Check a lower bound before allocating the extra measures. The archive
// checks the complete encoded size, including all other files, before ZIP.
const perMeasure = '<MasterBar><Bars>0</Bars></MasterBar><Voice id="0"><Beats>0</Beats></Voice>'.length
const perStaff = '<Bar id="0"><Voices>0</Voices></Bar>'.length
const perSplit = '<Beat id="0"><Rhythm ref="0"/></Beat><Rhythm id="0"><NoteValue>Half</NoteValue></Rhythm>'.length
const perTie = '<Note id="0"><Tie origin="true" destination="true"/></Note>'.length

function checkExtension(tree, sources, first, left, [units, parts], limit) {
  const measure = BigInt(perMeasure + perStaff * refs(tree.masters.at(-1), 'Bars').length)
  const encoder = new TextEncoder(), serializer = new XMLSerializer(), sizes = new WeakMap()
  function tieBytes(head) {
    if (!sizes.has(head)) {
      const props = one(head, 'Properties')
      const bytes = props ? encoder.encode(serializer.serializeToString(props)).byteLength : 0
      sizes.set(head, BigInt(perTie + bytes))
    }
    return sizes.get(head)
  }
  let elapsed = [0n, 1n], splitBytes = 0n, count = 0n
  for (let i = first; i < sources.length; i++) {
    const source = sources[i]
    // Floor at the onset, ceil at the end. A note ending on the barline
    // has no fragment in the next measure.
    const start = elapsed[0] * parts / (elapsed[1] * units)
    elapsed = addRational(elapsed, i === first ? left : lengthOf(source.beat))
    count = 1n + (elapsed[0] * parts - 1n) / (elapsed[1] * units)
    const fragments = count - start
    if (fragments > 1n || source.parts.length) {
      const bytes = source.heads.reduce((n, head) => n + tieBytes(head), BigInt(perSplit))
      splitBytes += fragments * bytes
    }
  }
  if (measure * count + splitBytes > BigInt(limit))
    problem(sources[first], '마디 ' + count + '개를 추가하면 악보 읽기 한도를 넘습니다. 음표 길이나 박자표를 확인하세요.')
}

export function planRebar(tree, score, { track, staff, voice }, first, last, limit, graceType) {
  const pos = { track, staff, voice, bar: first, beat: 0, note: 0 }
  const stave = selectedStaff(score, pos)
  integer(voice, 0, 3, '성부')
  integer(first, 0, score.masterBars.length - 1, '첫 마디')
  integer(last, first, score.masterBars.length - 1, '마지막 마디')
  if (!stave.bars.some(b => b.voices[voice])) throw new Error('보표에서 정리할 성부를 선택하세요.')
  const { staffSlot } = gpPlace(tree, score, pos)
  const rows = [], sources = []
  let zone = 0, startAt = 0, segment = 0
  for (let bar = first; bar <= last; bar++) {
    if (bar > first && jump(tree, score, bar)) zone++
    const row = readBar(tree, score, { ...pos, bar }, sources, zone, graceType)
    if (row.fixed) {
      // Links must stay within one movable passage, even when both ends
      // are selected and an intervening free measure contains no notes.
      checkConnections(sources.slice(segment), first, last)
      segment = sources.length
      rows.push(row)
      startAt = rows.length
      continue
    }
    // A missing voice is silence in this measure, not an invitation to
    // pull the next phrase forward. Only earlier overflow can fill it.
    if (!row.ids.length) startAt = rows.length + 1
    rows.push({ ...row, startAt })
  }
  if (rows.every(row => row.fixed))
    throw new Error('못갖춘마디와 자유 박자는 그대로 둡니다. 박자표에 맞춰 정리할 마디도 선택하세요.')
  checkConnections(segment ? sources.slice(segment) : sources, first, last)
  checkFollowingSimile(tree, staffSlot, last)
  let cursor = 0
  for (const [index, source] of sources.entries()) {
    if (source.beat.graceType) continue
    cursor = Math.max(cursor, rows[source.pos.bar - first].startAt)
    let left = lengthOf(source.beat)
    if (left[0] <= 0n) problem(source, '길이가 있는 박을 선택하세요.')
    while (left[0] > 0n) {
      if (cursor === rows.length) {
        if (last !== score.masterBars.length - 1)
          problem(source, '선택 구간의 시간이 부족합니다. 다음 마디까지 선택하거나 빈 마디를 넣으세요.')
        const { capacity } = rows.at(-1)
        if (cursor === last - first + 1) {
          if (jump(tree, score, last + 1)) problem(source, '반복이나 이동 기호 뒤에 새 마디를 이어 붙일 수 없습니다.')
          checkExtension(tree, sources, index, left, capacity, limit)
        }
        rows.push({ pos: { ...pos, bar: first + cursor }, capacity, remaining: capacity, zone, ids: [], parts: [] })
      }
      const row = rows[cursor]
      if (row.fixed)
        problem(source, (row.pos.bar + 1) + '마디로 넘칠 수 없습니다. 자유 박자 앞의 음가를 줄이거나 마디를 더 넣으세요.')
      const fits = cmpRational(left, row.remaining) <= 0
      const amount = fits ? left : row.remaining
      place(row, source, amount, !source.parts.length && fits)
      left = subRational(left, amount)
      if (row.remaining[0] === 0n) cursor++
    }
  }
  const editable = rows.filter(row => !row.fixed)
  for (const row of editable) if (row.ids.length || row.parts.length) complete(row)
  const changed = editable.some(({ ids, parts }) => ids.length !== parts.length ||
    parts.some((p, i) => p.value || p.source.id !== ids[i]))
  if (!changed) throw new Error('선택한 성부가 이미 마디마다 박자표에 맞습니다.')
  return { rows, sources, staffSlot, stave, voice }
}
