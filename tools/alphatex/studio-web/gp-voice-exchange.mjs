import { pasteBeats, pasteVoiceBars, pasteVoiceParts } from './gp-beat-clip.mjs'
import { spans } from './gp-beat-clip-links.mjs'
import { beatSpan, isBeatRange, passageName } from './gp-beat-selection.mjs'
import { selectedBars } from './gp-selection.mjs'
import { selectedStaff } from './gp-transpose-instrument.mjs'
import { integer } from './gp-tree.mjs'
import { partsFormat, partsVersion, passageData, passageText } from './gp-voice-data.mjs'
import { localCopy, replacements, values } from './gp-voice-material.mjs'
import { maxCopies } from './gp-paste-options.mjs'
import { copySections, planSections, sectionBytes } from './gp-passage-sections.mjs'
import { copyTempo, planTempo, tempoBytes } from './gp-passage-tempo.mjs'

function address(current, pos, unit) {
  if (pos?.selected === false || !pos) throw new Error('보낼 박이나 마디를 먼저 선택하세요.')
  if (unit === 'beats') return beatSpan(pos)
  const staff = selectedStaff(current.score, pos)
  const { first, last } = selectedBars(pos)
  const length = staff.bars[last]?.voices[pos.voice]?.beats.length
  if (!length) throw new Error('선택한 마지막 마디의 성부에 박이 없습니다.')
  return { start: { ...pos, bar: first, beat: 0 }, end: { ...pos, bar: last, beat: length - 1 } }
}

export function writePassage(current, pos, { engine }) {
  const unit = isBeatRange(pos) ? 'beats' : 'bars'
  const { start, end } = address(current, pos, unit)
  return passageText(values(current, start, end, unit, engine.model))
}

// A missing secondary voice is not a rest. Break at each gap so that
// the corresponding measures at the destination retain their own music.
function copyTrack(current, track, first, last, model) {
  const part = current.score.tracks[track]
  const runs = []
  for (const staff of part.staves) {
    const active = new Map()
    for (let bar = first; bar <= last; bar++) {
      const row = staff.bars[bar]
      if (!row || row.simileMark) throw new Error((bar + 1) + '마디를 확인하고 반복 기호를 먼저 펼치세요.')
      for (const voice of row.voices) {
        if (voice.isEmpty) continue
        const where = { track, staff: staff.index, voice: voice.index, bar, note: 0 }
        let run = active.get(voice.index)
        if (!run || run.end.bar !== bar - 1) {
          run = { start: { ...where, beat: 0 } }
          active.set(voice.index, run)
          runs.push(run)
        }
        run.end = { ...where, beat: voice.beats.length - 1 }
      }
    }
  }
  if (!runs.length) throw new Error('선택한 마디에 기보한 음표나 쉼표가 없습니다.')
  return { number: track + 1, runs: runs.map(({ start, end }) => ({
    staff: start.staff, voice: start.voice, offset: start.bar - first,
    passage: values(current, start, end, 'bars', model),
  })) }
}

export function writeParts(current, pos, selected, { engine, sections = false, tempo = false }) {
  if (!pos || pos.selected === false) throw new Error('보낼 마디를 먼저 선택하세요.')
  const { first, last } = selectedBars(pos)
  integer(first, 0, current.score.masterBars.length - 1, '시작 마디')
  integer(last, first, current.score.masterBars.length - 1, '끝 마디')
  const tracks = [...new Set(selected)].sort((a, b) => a - b)
  if (!tracks.length) throw new Error('보낼 트랙을 하나 이상 선택하세요.')
  const parts = tracks.map(track => {
    integer(track, 0, current.score.tracks.length - 1, '트랙')
    try { return copyTrack(current, track, first, last, engine.model) }
    catch (error) { throw new Error((track + 1) + '번 트랙 · ' + error.message, { cause: error }) }
  })
  return passageText({ format: partsFormat, version: partsVersion, length: last - first + 1, tracks: parts,
    sections: sections ? copySections(current.tree, first, last) : null,
    tempo: tempo ? copyTempo(current, first, last) : null })
}

function checkKind(staff, data) {
  if (staff.isPercussion !== data.drums) throw new Error('같은 종류의 악기를 선택하세요. 드럼은 드럼으로만 옮길 수 있습니다.')
}

function receiveParts(data, current, pos, deps, choose) {
  const { score } = current
  const numbers = data.tracks.map(track => track.number)
  const offered = { sections: data.sections !== null, tempo: data.tempo !== null }
  const { targets, times = 1, sections = false, tempo = false } = choose
    ? choose(numbers, offered) : { targets: numbers.map((_, i) => pos.track + i) }
  if (targets.length !== numbers.length || new Set(targets).size !== targets.length)
    throw new Error('각 파트를 서로 다른 트랙으로 보내세요.')
  const { first } = selectedBars(pos)
  integer(times, 1, maxCopies, '마디를 붙이는 횟수')
  if (sections && !offered.sections || tempo && !offered.tempo)
    throw new Error('보낸 쪽에서 포함한 구간과 빠르기만 선택하세요.')
  if (times > Math.floor((score.masterBars.length - first) / data.length))
    throw new Error('받을 마디가 부족합니다. 먼저 마디를 더 만드세요.')
  const end = first + times * data.length
  const move = { unit: 'bars', anchor: first, bar: end - 1, beat: 0, note: 0,
    track: targets[0], staff: data.tracks[0].runs[0].staff, voice: data.tracks[0].runs[0].voice }
  if (times > 1 && (sections || tempo)) {
    const encoder = new TextEncoder(), xml = new XMLSerializer()
    const size = node => encoder.encode(xml.serializeToString(node)).length
    const bytes = (sections ? sectionBytes(current.tree, data.sections, size) : 0) +
      (tempo ? tempoBytes(current.tree, data.tempo, size) : 0)
    if (bytes * times > new deps.engine.Settings().importer.maxDecodingBufferSize)
      throw new Error('구간과 빠르기가 악보 크기 한도를 넘습니다. 붙이는 횟수를 줄이세요.')
  }
  const master = []
  if (sections) master.push(planSections(current, data.sections, first, end))
  if (tempo) master.push(planTempo(current, data.tempo, first, end))
  const details = [data.tracks.length + '개 트랙 · ' + passageName(move) + '에서 기보한 성부만 교체 · ' + times + '회',
    ...master.map(item => item.summary)]
  const parts = []
  for (const [i, source] of data.tracks.entries()) {
    const track = integer(targets[i], 0, score.tracks.length - 1, '받을 트랙')
    for (const { staff, voice, offset, passage } of source.runs) {
      const start = { track, staff, voice, bar: first + offset, beat: 0, note: 0 }
      const label = source.number + ' → ' + (track + 1) + '번 트랙 · ' + (staff + 1) + '번 보표 ' +
        (voice + 1) + '성부'
      try {
        const target = selectedStaff(score, start)
        checkKind(target, passage)
        const block = localCopy(passage, target, deps)
        for (let bar = start.bar; bar < end; bar += data.length) {
          const location = { ...start, bar }
          const last = { bar: bar + passage.bars.length - 1 }
          details.push(label + ' · ' + passageName({ bar: last.bar, anchor: bar }) + ' · ' +
            replacements(target, location, last, passage))
          parts.push({ pos: location, block })
        }
      } catch (error) { throw new Error(label + ' · ' + error.message, { cause: error }) }
    }
  }
  const voices = pasteVoiceParts(parts)
  return { move, description: details.join('\n'), selection: { targets, times, sections, tempo },
    paste(tree, score, views, id, engine) {
      const check = voices(tree, score, views, id, engine)
      for (const item of master) item.apply(tree)
      return next => {
        check(next)
        for (const item of master) item.verify(next, engine)
      }
    } }
}

function receiveVoice(data, current, pos, deps) {
  const staff = selectedStaff(current.score, pos)
  checkKind(staff, data)
  const first = isBeatRange(pos) ? beatSpan(pos).start : { ...pos, bar: selectedBars(pos).first }
  const whole = data.unit === 'bars'
  const start = { ...first, beat: whole ? 0 : first.beat, note: 0 }
  const count = data.bars.reduce((sum, bar) => sum + bar.beats.length, 0)
  const last = whole ? { bar: start.bar + data.bars.length - 1 }
    : spans(current.tree, current.score, start, { count }).selected.at(-1).pos
  if (last.bar >= staff.bars.length) throw new Error('받을 마디가 부족합니다. 먼저 마디를 더 만드세요.')
  const clip = localCopy(data, staff, deps)
  const move = { unit: data.unit, bar: last.bar, anchor: start.bar, beat: last.beat ?? 0, note: 0,
    ...(!whole && { anchorBeat: start.beat }) }
  const paste = whole ? pasteVoiceBars(clip, start) : pasteBeats(clip, start, { mode: 'replace' })
  return { move, description: (pos.track + 1) + '번 트랙 · ' + (pos.staff + 1) + '번 보표 · ' +
    (pos.voice + 1) + '성부 · ' + passageName(move) + ' 교체 · ' + count + '개 박 · ' + replacements(staff, start, last, data), paste }
}

export function readPassage(text, current, pos, deps, choose) {
  if (!pos || pos.selected === false) throw new Error('받을 위치를 선택하세요.')
  const data = passageData(text)
  const { paste, ...preview } = data.format === partsFormat
    ? receiveParts(data, current, pos, deps, choose) : receiveVoice(data, current, pos, deps)
  return { ...preview,
    change(tree, score, ...rest) {
      if (score !== current.score) throw new Error('악보가 바뀌었습니다. 받을 위치를 다시 확인하세요.')
      return paste(tree, score, ...rest)
    } }
}
