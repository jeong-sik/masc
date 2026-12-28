import { beatIn } from './gp-beat-selection.mjs'
import { previewLyrics, trackLines, verseIndex } from './gp-lyrics-plan.mjs'
import { address, editableBeats } from './gp-notation-beats.mjs'
import { append, child, children, field, one, scoreText, textOf } from './gp-tree.mjs'
import { checkVoices, rhythm } from './gp-voice-assist-check.mjs'

function writeText(node, value) {
  if (node.childElementCount) throw new Error('가사 안에 다른 기호가 있어 직접 바꿀 수 없습니다.')
  if (node.textContent === value) return
  // The GP reader trims plain text. A CDATA section keeps leading spaces
  // and a plus sign converted to a space inside an individual syllable.
  if (value && !value.includes(']]>')) node.replaceChildren(node.ownerDocument.createCDATASection(value))
  else node.textContent = value
}

function writeSource(tree, track, { verse, start, text }) {
  const part = tree.row('Tracks', tree.order[track])
  const lines = trackLines(tree, track)
  if (text === null && !lines[verse]) return
  if (children(part, 'Lyrics').length > 1 || tree.order.indexOf(tree.order[track]) !== tree.order.lastIndexOf(tree.order[track]))
    throw new Error('트랙의 가사 위치를 구별할 수 없습니다.')
  const lyrics = child(part, 'Lyrics')
  lyrics.setAttribute('dispatched', 'true')
  while (lines.length <= verse) {
    const line = append(lyrics, 'Line')
    append(line, 'Text')
    append(line, 'Offset', 0)
    lines.push(line)
  }
  const line = lines[verse]
  if (children(line, 'Text').length > 1 || children(line, 'Offset').length > 1)
    throw new Error('한 절에 가사나 시작 마디가 두 번 기록되어 있습니다.')
  writeText(child(line, 'Text'), text ?? '')
  field(line, 'Offset', text === null ? 0 : start)
}

function writeWords(pulse, words) {
  if (children(pulse, 'Lyrics').length > 1) throw new Error('이 박에는 가사가 두 곳에 기록되어 있습니다.')
  const lyrics = child(pulse, 'Lyrics')
  const lines = children(lyrics, 'Line')
  while (lines.length < words.length) lines.push(append(lyrics, 'Line'))
  for (const [i, word] of words.entries()) writeText(lines[i], word)
  for (const extra of lines.slice(words.length)) {
    if (extra.childElementCount || extra.attributes.length)
      throw new Error('가사와 함께 저장된 다른 기호를 지울 수 없습니다.')
    extra.remove()
  }
  if (!lyrics.childElementCount && !lyrics.attributes.length) lyrics.remove()
}

function changedWords(beat, verse, next) {
  const words = beat.lyrics?.slice() ?? []
  while (words.length <= verse) words.push('')
  words[verse] = next
  if (!next) while (words.length && !words.at(-1)) words.pop()
  return words
}

function expectedVoices(edits) {
  const changes = new Map()
  for (const [source, patch] of edits) {
    const voice = source.voice, bar = voice.bar
    if (!changes.has(bar)) changes.set(bar, { voices: bar.voices.slice() })
    const { voices } = changes.get(bar)
    if (voices[voice.index] === voice) voices[voice.index] = { isEmpty: voice.isEmpty, beats: voice.beats.slice() }
    const before = Object.fromEntries(rhythm.map(key => [key, source[key]]))
    voices[voice.index].beats[source.index] = { ...before, notes: source.notes, playbackStart: source.playbackStart,
      lyrics: source.lyrics, ...patch }
  }
  return changes
}

const dispatched = tree => Array.from(tree.doc.getElementsByTagName('Beat')).some(beat => one(beat, 'Lyrics'))
const sources = tree => tree.order.map((_, track) => trackLines(tree, track)
  .map(line => ({ text: textOf(line, 'Text'), offset: textOf(line, 'Offset') })))

// alphaTab stops dispatching every track's text as soon as the file
// contains even one beat-level lyric. Preserve the other tracks' visible
// syllables as individual beats before entering that mode.
function applyWords(tree, score, edits, writingLyrics) {
  if (writingLyrics && !dispatched(tree)) {
    for (const track of score.tracks) for (const staff of track.staves) for (const bar of staff.bars)
      for (const voice of bar.voices) for (const beat of voice.beats) if (beat.lyrics?.length)
        edits.set(beat, { lyrics: beat.lyrics.slice(), ...edits.get(beat) })
  }
  const expected = sources(tree)
  const beats = [...edits.keys()]
  const pulses = editableBeats(tree, score, beats.map(address))
  for (const [i, pulse] of pulses.entries()) {
    const { lyrics, text } = edits.get(beats[i])
    if (lyrics) writeWords(pulse, lyrics)
    if (text === null) field(pulse, 'FreeText', null)
    else if (text !== undefined) writeText(child(pulse, 'FreeText'), text)
  }
  // A blank is deliberate when the last visible syllable is erased but
  // the file still has a separate source text. Otherwise that source
  // would reappear on the next read.
  if (writingLyrics && beats.length && !dispatched(tree) && expected.some(lines => lines.some(line => line.text))) {
    edits.get(beats[0]).lyrics = ['']
    writeWords(pulses[0], [''])
  }
  const check = checkVoices(score, { changes: expectedVoices(edits) })
  return next => {
    check(next)
    const saved = sources(next.tree)
    if (saved.length !== expected.length || expected.some((lines, i) => lines.length !== saved[i].length ||
        lines.some((line, j) => line.text !== saved[i][j].text || line.offset !== saved[i][j].offset)))
      throw new Error('다시 연 트랙의 가사나 시작 마디가 달라져 편집을 취소했습니다.')
  }
}

export function setLyrics(pos, { verse, start, text }) {
  return (tree, score) => {
    const input = { verse, start, text: text === null ? null : scoreText(text) }
    const rows = previewLyrics(score, pos, input)
    const edits = new Map()
    for (const row of rows) if (row.before !== row.after) {
      const beat = beatIn(score, row.pos)
      edits.set(beat, { lyrics: changedWords(beat, verse, row.after) })
    }
    const line = trackLines(tree, pos.track)[verse]
    if (!edits.size && (input.text ?? '') === textOf(line, 'Text') &&
        (input.text === null || Number(textOf(line, 'Offset')) === start))
      throw new Error('이 절에 바뀐 가사가 없습니다.')
    writeSource(tree, pos.track, input)
    return applyWords(tree, score, edits, true)
  }
}

// The single-beat tool edits the printed syllable. Keep the track text
// (including comments) available for a future full-verse edit.
export function setBeatText(pos, text, lyric, verse = 0) {
  return (tree, score) => {
    verseIndex(verse)
    const beat = beatIn(score, pos)
    if (!beat || beat.isEmpty) throw new Error('가사나 지시를 적을 박을 선택하세요.')
    const patch = {}
    if (text !== undefined && (beat.text ?? '') !== text) patch.text = scoreText(text) || null
    if (lyric !== undefined && (beat.lyrics?.[verse] ?? '') !== lyric)
      patch.lyrics = changedWords(beat, verse, scoreText(lyric))
    if (!Object.keys(patch).length) throw new Error('이 박에 바뀐 가사나 지시가 없습니다.')
    return applyWords(tree, score, new Map([[beat, patch]]), patch.lyrics !== undefined)
  }
}
