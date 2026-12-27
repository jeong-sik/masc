import { address } from './gp-notation-beats.mjs'
import { selectedStaff } from './gp-transpose-instrument.mjs'
import { children, integer, one, textOf } from './gp-tree.mjs'

export const verseCount = 5
export const verseIndex = verse => integer(verse, 0, verseCount - 1, '가사 행')
export const trackLines = (tree, track) =>
  children(one(tree.row('Tracks', tree.order[track]), 'Lyrics'), 'Line')

export function lyricText(value) {
  if (typeof value !== 'string' || /[\u0000-\u0008\u000b\u000c\u000e-\u001f\ud800-\udfff\ufffe\uffff]/u.test(value))
    throw new Error('악보에 기록할 수 없는 문자가 있습니다.')
  return value.replace(/\r\n?/gu, '\n')
}

// A separator consumes one attack. An extra separator therefore holds
// the previous syllable for one more attack without printing a second word.
export function syllables(input) {
  const text = lyricText(input).replace(/\n+|\t/gu, ' ')
  const words = []
  let current = ''
  for (let i = 0; i < text.length; i++) {
    const c = text[i]
    if (c === '[') {
      const end = text.indexOf(']', i + 1)
      if (end === -1 || text.slice(i + 1, end).includes('['))
        throw new Error('가사 메모를 대괄호 한 쌍으로 감싸세요.')
      i = end
      if (!current && text[i + 1] === ' ') i++
    } else if (c === ']') throw new Error('가사 메모의 여는 대괄호가 없습니다.')
    else if (c === ' ' || c === '-') {
      words.push(c === '-' && current ? current + '-' : current)
      current = ''
    } else current += c === '+' ? ' ' : c
  }
  if (current) words.push(current)
  if (!words.some(word => word.trim())) throw new Error('악보에 표시할 음절을 입력하세요.')
  return words
}

function melody(score, track) {
  const staff = selectedStaff(score, { track, staff: 0 })
  return staff.bars.flatMap(bar => (bar.voices[0]?.beats ?? []).filter(beat => !beat.isEmpty))
}
const attack = beat => !beat.isRest && !beat.graceType && !beat.voice.bar.simileMark &&
  beat.notes.some(note => !note.isTieDestination)
const wordAt = (beat, verse) => beat.lyrics?.[verse] ?? ''

// Changing tempo, pedal, a different verse or free text also reopens the
// GP file. A draft still refers to the same line if its source, printed
// syllables and eligible positions are unchanged.
export function sameVerse(previous, tree, score, verse) {
  const { track } = previous
  if (previous.score.masterBars.length !== score.masterBars.length) return false
  const old = trackLines(previous.tree, track)[verse], current = trackLines(tree, track)[verse]
  if (textOf(old, 'Text') !== textOf(current, 'Text') ||
      Number(textOf(old, 'Offset')) !== Number(textOf(current, 'Offset'))) return false
  const before = melody(previous.score, track), after = melody(score, track)
  return before.length === after.length && before.every((beat, i) => {
    const next = after[i]
    return beat.voice.bar.index === next.voice.bar.index && beat.index === next.index &&
      beat.playbackStart === next.playbackStart && beat.playbackDuration === next.playbackDuration &&
      attack(beat) === attack(next) && wordAt(beat, verse) === wordAt(next, verse)
  })
}

// GP stores the original text and starting measure separately from the
// syllables visible on each beat. Keep the source spelling and comments
// when available. A beat-only document can be edited from its sung line.
export function readVerse(tree, score, { track, bar }, verse) {
  const beats = melody(score, track)
  const line = trackLines(tree, track)[verseIndex(verse)]
  const raw = textOf(line, 'Text')
  const existing = beats.filter(beat => wordAt(beat, verse))
  const start = existing[0]?.voice.bar.index ?? bar
  let text = ''
  if (existing.length) {
    const first = beats.findIndex(b => b.voice.bar.index === start)
    const last = beats.indexOf(existing.at(-1))
    const slots = beats.slice(first, last + 1).filter(b => attack(b) || wordAt(b, verse))
    text = slots.map((beat, i) => {
      const word = wordAt(beat, verse).replaceAll(' ', '+')
      return word + (i === slots.length - 1 || word.endsWith('-') ? '' : ' ')
    }).join('')
  }
  const printed = { verse, start, text }
  return { verse, start: raw ? Number(textOf(line, 'Offset')) : start, text: raw || text,
    printed, occupied: !!raw || existing.length > 0 }
}

// A null text explicitly clears this verse. Empty editor input never
// silently deletes existing lyrics. Include old positions in the preview
// even when a later starting bar moves the entire line.
export function previewLyrics(score, { track }, { verse, start, text }) {
  verseIndex(verse)
  integer(start, 0, score.masterBars.length - 1, '가사 시작 마디')
  const words = text === null ? [] : syllables(text)
  const rows = []
  let i = 0
  for (const beat of melody(score, track)) {
    const before = wordAt(beat, verse)
    const assigned = beat.voice.bar.index >= start && i < words.length && attack(beat)
    if (before || assigned) {
      const after = assigned ? words[i++] : ''
      rows.push({ pos: address(beat), before, after, assigned })
    }
  }
  if (i < words.length)
    throw new Error('음절을 놓을 박이 ' + (words.length - i) + '개 부족합니다. 시작 마디나 가사를 확인하세요.')
  return rows
}
