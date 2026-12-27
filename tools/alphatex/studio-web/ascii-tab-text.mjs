import { integer } from './gp-tree.mjs'
import { checkTuning, fretTokens, fullRest, meter, noteValue, pitchOf, readValue, stringName, tempoBpm,
  verifyBar, writeFret, writeValue } from './ascii-tab-values.mjs'

const same = (a, b) => a.length === b.length && a.every((item, i) => item === b[i])
const parts = text => text.trim().split(/\s+/u)
const count = text => /^\d+$/u.test(text) ? Number(text) : NaN

function labelOf(text, number) {
  const label = text.trim().replaceAll('♭', 'b').replaceAll('♯', '#')
  if (!label || count(label) === number) return ''
  pitchOf(label)
  return label
}

function labelTogether(a, b, i) {
  if (!a || !b) return a || b
  const first = pitchOf(a), next = pitchOf(b)
  if (first.pitchClass !== next.pitchClass || first.midi !== null && next.midi !== null && first.midi !== next.midi)
    throw new Error((i + 1) + '번 줄의 조율이 도중에 바뀝니다. 서로 다른 조율은 파일을 나누세요.')
  return first.midi === null ? b : a
}

// Frets in a chord may be left or right aligned. Overlapping numbers
// which agree on neither edge cannot be placed on a single attack.
function onsets(tokens, number) {
  const groups = []
  for (const token of tokens.sort((a, b) => a.start - b.start)) {
    const last = groups.at(-1)
    if (!last || token.start >= last.end)
      groups.push({ start: token.start, end: token.end, items: [token] })
    else {
      last.end = Math.max(last.end, token.end)
      last.items.push(token)
    }
  }
  return groups.map(({ start, end, items }) => {
    if (!items.every(t => t.start === start) && !items.every(t => t.numberEnd === items[0].numberEnd))
      throw new Error(number + '마디의 프렛이 겹칩니다. 화음은 첫 자리나 끝 자리를 세로로 맞추세요.')
    return { start, end, notes: items.map(t => t.note).sort((a, b) => a.string - b.string) }
  })
}

function scan(text) {
  if (typeof text !== 'string') throw new Error('ASCII TAB 텍스트가 필요합니다.')
  let labels, tuning = null, capo = null, program = null, title, name, time, tempo = null, rhythm
  const bars = [], lines = [], warnings = []
  let ignored = 0, notes = 0
  function finish() {
    if (!lines.length) return
    const first = lines[0], where = first.line + '행부터 시작하는 TAB'
    if (labels && labels.length !== lines.length) throw new Error(where + '의 줄 수가 다릅니다.')
    if (rhythm && rhythm.length !== first.cells.length) throw new Error(where + '의 마디 수와 Rhythm 행이 다릅니다.')
    labels = lines.map((row, i) => {
      if (row.left !== first.left || row.cells.length !== first.cells.length ||
        row.cells.some((cell, j) => cell.length !== first.cells[j].length))
        throw new Error(row.line + '행의 마디선을 ' + first.line + '행과 세로로 맞추세요.')
      return labelTogether(labels?.[i], row.label, i)
    })
    for (const [j, cell] of first.cells.entries()) {
      const number = bars.length + 1
      if (!cell.length) throw new Error(number + '마디가 비었습니다. 쉬는 마디는 -로 채우세요.')
      const tokens = lines.flatMap((row, i) => fretTokens(row.cells[j], i + 1, row.line, number))
      notes += tokens.length
      const groups = onsets(tokens, number)
      bars.push({ number, width: cell.length, groups, rhythm: rhythm?.[j], time, tempo })
    }
    lines.length = 0
    rhythm = undefined
  }
  for (const [i, raw] of text.replace(/^\uFEFF/u, '').split(/\r\n?|\n/u).entries()) {
    const row = raw.trimEnd(), line = i + 1
    if (row.trimStart().startsWith('#') || !row.includes('|')) {
      finish()
      if (!row) continue
      const entry = /^\s*#\s*([a-z]+)\s*:\s*(.*)$/iu.exec(row)
      if (!entry) {
        if (/^\s*#\s*(?:rhythm|tuning|meter|capo|tempo|program)\b/iu.test(row))
          throw new Error(line + '행에서 항목 이름 뒤에 콜론을 넣으세요.')
        ignored++
        continue
      }
      const value = entry[2]
      switch (entry[1].toLowerCase()) {
        case 'title': title = value; break
        case 'track': name = value; break
        case 'meter': {
          const match = /^(\d+)\/(\d+)$/u.exec(value)
          if (!match) throw new Error(line + '행의 박자표를 4/4처럼 적으세요.')
          time = meter(Number(match[1]), Number(match[2]))
          break
        }
        case 'tempo': tempo = tempoBpm(count(value)); break
        case 'capo':
          if (bars.length || capo !== null) throw new Error('카포 위치는 첫 TAB 앞에 한 번만 적으세요.')
          capo = integer(count(value), 0, 127, '카포')
          break
        case 'program':
          if (bars.length || program !== null) throw new Error('악기 번호는 첫 TAB 앞에 한 번만 적으세요.')
          program = integer(count(value), 0, 127, '악기 번호')
          break
        case 'tuning':
          if (bars.length || tuning) throw new Error('조율은 첫 TAB 앞에 한 번만 적으세요.')
          tuning = parts(value).map(label => {
            const pitch = /^\d+$/u.test(label) ? count(label) : pitchOf(label).midi
            if (pitch === null) throw new Error('Tuning에는 E4처럼 옥타브까지 적으세요.')
            return integer(pitch, 0, 127, '개방현')
          })
          break
        case 'rhythm':
          if (rhythm) throw new Error(line + '행 앞의 Rhythm에 해당하는 TAB이 없습니다.')
          rhythm = value.split('|').map(bar => parts(bar).map(readValue))
          break
        default: ignored++
      }
      continue
    }
    if (row.includes('\t')) throw new Error(line + '행에 탭 문자가 있습니다. 열을 공백과 -로 맞추세요.')
    const [prefix, ...cells] = row.split('|')
    if (cells.pop() !== '' || !cells.length) throw new Error(line + '행의 시작과 끝에 마디선 |을 적으세요.')
    lines.push({ line, label: labelOf(prefix, lines.length + 1), left: prefix.length, cells })
  }
  finish()
  if (!bars.length) throw new Error('마디선으로 구분한 TAB이 없습니다.')
  if (rhythm) throw new Error('마지막 Rhythm에 해당하는 TAB이 없습니다.')
  const timed = !!bars[0].rhythm
  if (bars.some(bar => !!bar.rhythm !== timed)) throw new Error('모든 TAB 단에 Rhythm을 적거나 모두 빼세요.')
  if (!tuning && labels.every(label => label && pitchOf(label).midi !== null))
    tuning = labels.map(label => pitchOf(label).midi)
  if (tuning) checkTuning(labels, tuning, capo ?? 0)
  if (ignored) warnings.push('TAB 밖의 설명 ' + ignored + '행은 악보에 옮기지 않습니다.')
  if (bars.some(b => b.time && (b.time.numerator !== bars[0].time?.numerator || b.time.denominator !== bars[0].time?.denominator)))
    warnings.push('첫 마디 이후의 박자 변화도 파일에 적힌 대로 적용합니다.')
  if (bars.some(b => b.tempo !== bars[0].tempo)) warnings.push('도중에 바뀌는 빠르기도 파일에서 읽습니다.')
  return { labels, tuning, capo, program, title, name, bars, timed, notes, warnings }
}

export function inspectAsciiTab(text) {
  const { labels, tuning, capo, program, title, name, bars, timed, notes, warnings } = scan(text)
  return {
    labels, strings: labels.length, tuning, capo, program, title, name, notes, timed, bars: bars.length, warnings,
    numerator: bars[0].time?.numerator ?? null, denominator: bars[0].time?.denominator ?? null, tempo: bars[0].tempo,
  }
}

function pulseGrid(bar, duration, columns, time) {
  const { number, width, rhythm, groups } = bar
  if (!rhythm && columns === 0)
    return groups.length ? groups.map(group => ({ value: duration, heads: group.notes })) : [{ value: fullRest(), heads: [] }]
  const cell = rhythm ? width / rhythm.length : columns
  if (!Number.isSafeInteger(cell) || cell < 1 || width % cell)
    throw new Error(number + '마디의 ' + width + '글자를 같은 너비의 칸으로 나눌 수 없습니다.')
  if (!rhythm) {
    // Check the meter before allocating rests for an arbitrarily long row.
    const expected = time.numerator * duration.duration / time.denominator
    if (!Number.isInteger(expected)) throw new Error(number + '마디를 선택한 음가로 나눌 수 없습니다. 더 짧은 음가를 선택하세요.')
    if (width / cell !== expected)
      throw new Error(number + '마디는 ' + expected + '칸이 필요하지만 현재 ' + width / cell + '칸입니다. 음가 또는 한 칸의 글자 수를 바꾸세요.')
  }
  const beats = Array.from({ length: width / cell }, (_, i) => ({ value: rhythm ? rhythm[i] : duration, heads: [] }))
  for (const group of groups) {
    const i = Math.floor(group.start / cell)
    if (group.end > (i + 1) * cell || beats[i].heads.length)
      throw new Error(number + '마디 ' + (i + 1) + '번째 칸의 프렛이 경계를 넘거나 두 음 묶음이 겹칩니다.')
    beats[i].heads = group.notes
  }
  return beats
}

export function readTab(text, options) {
  const raw = scan(text), { labels, timed, warnings } = raw
  const tuning = options.tuning ?? raw.tuning, capo = options.capo ?? raw.capo ?? 0
  checkTuning(labels, tuning, capo)
  if (raw.tuning && !same(raw.tuning, tuning)) throw new Error('Tuning에 적힌 개방현과 선택한 조율이 다릅니다.')
  const program = integer(options.program ?? raw.program ?? ([4, 5].includes(labels.length) ? 33 : 25), 0, 127, '악기 번호')
  const initial = raw.bars[0]
  let tempo = tempoBpm(options.tempo ?? initial.tempo)
  let time = meter(options.numerator ?? initial.time?.numerator, options.denominator ?? initial.time?.denominator)
  const duration = timed ? null : noteValue(options.duration)
  const columns = timed ? 0 : integer(options.columns ?? 0, 0, Number.MAX_SAFE_INTEGER, '한 칸 글자 수')
  if (!timed) warnings.push(columns ? '한 칸은 ' + columns + '글자입니다. 빈 칸은 쉼표로 읽었습니다.'
    : '글자 간격은 무시했습니다. 세로로 겹친 음마다 지정한 음가를 주고 빈 마디는 한 마디 쉬었습니다.')
  let previous = []
  const bars = raw.bars.map((bar, index) => {
    if (index && bar.time && bar.time !== raw.bars[index - 1].time) time = bar.time
    if (index && bar.tempo !== raw.bars[index - 1].tempo) tempo = bar.tempo
    const beats = pulseGrid(bar, duration, columns, time)
    for (const { heads } of beats) {
      for (const head of heads) {
        if (head.isTieDestination) {
          const prior = previous.find(n => n.string === head.string)
          if (!prior) throw new Error(bar.number + '마디 ' + head.string + '번 줄 붙임줄 바로 앞에 음이 없습니다.')
          head.fret = prior.fret
        }
        integer(head.fret, 0, 127 - capo - tuning[head.string - 1], bar.number + '마디 ' + head.string + '번 줄 프렛')
      }
      previous = heads
    }
    const measure = { ...time, tempo, beats }
    verifyBar(measure, bar.number)
    return measure
  })
  return { title: options.title ?? raw.title ?? '', name: raw.name, program, tuning, capo, bars, warnings }
}

function system(bars, tuning) {
  const labels = tuning.map(midi => stringName(midi))
  const padding = labels.reduce((max, label) => Math.max(max, label.length), 0)
  const lines = labels.map(label => label.padStart(padding) + '|')
  const rhythm = []
  for (const { beats } of bars) {
    let width = 2
    const cells = beats.map(({ heads }) => {
      const frets = new Map()
      for (const note of heads) {
        const value = writeFret(note)
        width = Math.max(width, value.length + 1)
        frets.set(note.string, value)
      }
      return frets
    })
    rhythm.push(beats.map(beat => writeValue(beat.value)).join(' '))
    for (const [i, line] of lines.entries())
      lines[i] = line + cells.map(cell => (cell.get(i + 1) ?? '').padEnd(width, '-')).join('') + '|'
  }
  return ['# Rhythm: ' + rhythm.join(' | '), ...lines, '']
}

const singleLine = text => text.replace(/[\r\n]+/gu, ' ').trim()
export function writeTab({ title, name, tuning, capo, program, bars }, perLine) {
  const out = ['# Title: ' + singleLine(title), '# Track: ' + singleLine(name),
    '# Tuning: ' + tuning.map(n => stringName(n, true)).join(' '), '# Capo: ' + capo, '# Program: ' + program]
  let prior, batch = []
  for (const bar of bars) {
    const meter = !prior || bar.numerator !== prior.numerator || bar.denominator !== prior.denominator
    const tempo = !prior || bar.tempo !== prior.tempo
    if (batch.length && (meter || tempo || batch.length === perLine)) {
      out.push(...system(batch, tuning))
      batch = []
    }
    if (meter) out.push('# Meter: ' + bar.numerator + '/' + bar.denominator)
    if (tempo) out.push('# Tempo: ' + bar.tempo)
    batch.push(bar)
    prior = bar
  }
  out.push(...system(batch, tuning))
  return out.join('\n')
}
