import { ticksPerQuarter } from '../score-performance.mjs'
import { tempoPoints, tempoSteps, writtenBars } from '../score-mix.mjs'
import { entrySlot, putPitch } from './gp-entry-edit.mjs'
import { noteAt } from './gp-pitches.mjs'
import { isBeatRange, passageName, selectionKey } from './gp-beat-selection.mjs'
import { writtenRange } from './gp-composition-range.mjs'
import { soundingBars, writtenHarmony } from './gp-written-harmony.mjs'
import { selectedStaff, writtenInstrument } from './gp-transpose-instrument.mjs'
import { integer, sameGpXml } from './gp-tree.mjs'
import { drumChannel } from './harmony.mjs'
import { busyPitches, meets } from './note-edits.mjs'
import { fretAt } from './score-fingering.mjs'

const snapshots = new WeakMap()
const previewVelocity = 96
const highestPitch = 127

// Use each master exactly once. The same printed measure can occur at
// several unrelated playback ticks, including in alternate endings.
function timeline(score) {
  const bars = writtenBars(score)
  const changes = new Map([[0, score.tempo]])
  for (const { tick, value } of tempoSteps(tempoPoints(score), bars)) changes.set(tick, value)
  const tempos = Array.from(changes, ([tick, bpm]) => ({ tick, bpm })).sort((a, b) => a.tick - b.tick)
  return { bars, tempos }
}

function staffMusic(staff, bars, port) {
  const notes = [], positions = new Map(), attacks = new WeakMap()
  const id = 'gp-' + staff.track.index + '-' + staff.index
  // The Studio overlap check identifies an instrument by MIDI port and
  // channel. Give each independent staff a local lane even when GP routes
  // both hands or several guitars to the same output.
  const channel = staff.isPercussion ? drumChannel : 0
  const track = { id, name: staff.track.name, program: staff.track.playbackInfo.program,
    channel, ports: [{ tick: 0, port }], notes }
  let copied, priorSource
  if (!staff.isPercussion) for (const [index, bar] of soundingBars(staff).entries()) {
    // The repeat sounds the same heads at a new location. Do not replace
    // the identities used to edit the attacks in the source measure.
    if (index === bar.index) copied = undefined
    else if (!copied || priorSource + 1 !== bar.index) copied = new WeakMap()
    const here = copied ?? attacks
    priorSource = bar.index
    for (const voice of bar.voices) for (const beat of voice.beats) {
      if (beat.graceType || !beat.notes.length) continue
      const tick = bars[index].tick + beat.displayStart
      const duration = beat.displayDuration
      for (const head of beat.notes) {
        // The continuation occupies its string but is not another attack
        // in the phrase compared with an earlier song.
        if (head.isTieDestination) {
          const attack = here.get(head.tieOrigin)
          if (!attack) throw new Error((index + 1) + '마디의 붙임줄 시작음을 확인하세요.')
          attack.duration = tick + duration - attack.tick
          here.set(head, attack)
          continue
        }
        // A muted strike reserves a string but has no harmonic pitch.
        const note = { id: id + '-' + notes.length, port, channel: head.isDead ? drumChannel : channel,
          tick, duration, pitch: head.realValue }
        notes.push(note)
        here.set(head, note)
        if (head.isStringed) positions.set(note.id, { string: staff.tuning.length + 1 - head.string, fret: head.fret })
      }
    }
  }
  notes.sort((a, b) => a.tick - b.tick || a.pitch - b.pitch)
  return { track, attacks, positions }
}

function fretboard({ tree, score }, pos, staff, positions) {
  const source = writtenInstrument(tree, score, pos)
  const transpose = staff.transpositionPitch
  // The composition panel works in sounding pitches. GP stores a guitar's
  // tuning before transposition, and its fret numbers relative to the capo.
  const low = Math.max(0, -transpose), high = Math.min(highestPitch, highestPitch - transpose)
  const instrument = source ? { ...source, tuning: source.tuning.map(open => open - transpose) }
    : { chromatic: true, tuning: [low], capo: 0, frets: high - low }
  return { instrument, stringed: !!source, positions: () => positions }
}

function inputFor(state, pitch, string, tick, duration) {
  const { track, draft, fretboard, instrument } = state
  integer(pitch, 0, highestPitch, 'MIDI 음높이')
  if (busyPitches(draft, track, tick, duration).has(pitch))
    throw new Error('이 박에 같은 높이의 음이 울립니다. 다른 음을 고르세요.')
  if (!fretboard.stringed) {
    if (string !== undefined) throw new Error('줄이 없는 악기입니다. 음높이로 입력하세요.')
    integer(pitch, instrument.tuning[0], instrument.tuning[0] + instrument.frets, '실음')
    return { midi: pitch }
  }
  const held = new Set(), fingers = fretboard.positions()
  for (const note of track.notes) {
    if (meets(note, { tick, duration }) && fingers.has(note.id)) held.add(fingers.get(note.id).string)
  }
  if (string !== undefined) integer(string, 1, instrument.tuning.length, '줄 번호')
  const lines = string === undefined ? instrument.tuning.map((_, i) => i + 1) : [string]
  const fingersForPitch = lines.map(line => ({ string: line, fret: fretAt(instrument, line, pitch) }))
    .filter(finger => finger.fret !== null).sort((a, b) => a.fret - b.fret)
  if (!fingersForPitch.length) throw new Error('이 음을 놓을 수 없습니다. 조율과 카포, 마지막 프렛을 확인하세요.')
  const finger = fingersForPitch.find(f => !held.has(f.string))
  if (!finger) throw new Error('이 음이 끝나기 전에 같은 줄을 쓰는 음표가 있습니다. 다른 줄을 고르세요.')
  return finger
}

function project(current) {
  const { score, tree, archiveId, id: revision } = current
  const { bars, tempos } = timeline(score)
  const music = new Map(), tracks = []
  for (const part of score.tracks) for (const staff of part.staves) {
    const line = staffMusic(staff, bars, tracks.length)
    music.set(staff, line)
    tracks.push(line.track)
  }
  const draft = { tracks, parts: [] }
  const song = { ...draft, id: archiveId, revision, ppq: ticksPerQuarter, bars, tempos }

  function cursor(pos, sections) {
    const staff = selectedStaff(score, pos)
    const range = writtenRange(score, bars, pos)
    const first = range.firstBar - 1, last = range.lastBar - 1
    const editRange = { ...range, startTick: bars[first].tick, endTick: bars[last].end }
    const next = bars[last + 1]
    const nextBar = next ? { bar: next.index + 1, startTick: next.tick, endTick: next.end } : null
    const line = music.get(staff)
    const { track, attacks, positions } = line
    const board = line.board ??= fretboard(current, pos, staff, positions)
    const voices = staff.bars[pos.bar].voices
    const beats = voices[integer(pos.voice, 0, 3, '성부')]?.beats ?? []
    const beat = beats[integer(pos.beat, 0, Math.max(0, beats.length - 1), '박')]
    const tick = bars[pos.bar].tick + (beat?.displayStart ?? 0)
    if (!Number.isSafeInteger(tick) || tick < bars[pos.bar].tick || tick >= bars[pos.bar].end)
      throw new Error('선택한 박이 마디의 기보 범위를 벗어납니다. 음가를 확인하세요.')
    const head = beat?.notes[pos.note]
    const attack = head?.isDead ? undefined : attacks.get(head)
    const here = entrySlot(current, pos)
    const entry = { tick, duration: here.duration, velocity: previewVelocity, pitch: attack?.pitch,
      string: positions.get(attack?.id)?.string }
    const firstBeat = staff.bars[last + 1]?.voices[pos.voice]?.beats.find(b => !b.graceType)
    const ahead = { track: pos.track, staff: pos.staff, voice: pos.voice, bar: last + 1, beat: firstBeat?.index ?? 0, note: 0 }
    const step = entrySlot(current, ahead).duration
    const writable = !staff.isPercussion
    const state = { archiveId, revision, song, tracks, draft, track, sections, range, editRange, nextBar, step, tick,
      nextTick: editRange.endTick, writtenHarmony: writtenHarmony(current, pos, bars),
      selectionLabel: isBeatRange(pos) ? passageName(pos) : undefined, selectionKey: selectionKey(pos),
      repeatedHere: !!staff.bars[pos.bar].simileMark, repeatedNext: !!staff.bars[last + 1]?.simileMark,
      entry, picked: new Set(attack ? [attack.id] : []), fretboard: board, instrument: board.instrument,
      fingers: board.stringed ? positions : undefined,
      writable, canSetSection: writable, busy: false, playing: false }
    return { state, ahead, beat }
  }

  function insert(pos, { pitch, tick, string }, { advance = false } = {}) {
    const { state, ahead, beat } = cursor(pos, [])
    if (!state.writable) throw new Error('음높이가 있는 악기를 고르세요.')
    const next = tick === state.nextTick
    if (!next && tick !== state.tick) throw new Error('선택한 박이나 다음 마디의 첫 박을 고르세요.')
    if (next ? state.repeatedNext : state.repeatedHere)
      throw new Error('앞 마디 반복 기호는 그대로 두고, 원래 음표가 있는 마디에서 수정하세요.')
    if (!next && beat?.graceType) throw new Error('꾸밈음 대신 본음을 선택하세요.')
    const target = next ? ahead : { ...pos }
    const duration = next ? state.step : state.entry.duration
    const offset = next ? 0 : tick - bars[pos.bar].tick
    if (!Number.isSafeInteger(duration) || duration <= 0) throw new Error('길이가 있는 본음을 선택하세요.')
    const input = inputFor(state, pitch, string, tick, duration)
    const edit = putPitch(current, target, input, { advance })
    const written = { ...target, ...edit.move }
    const destination = edit.next ? { ...edit.next, track: target.track, staff: target.staff, voice: target.voice } : written
    const move = { ...destination, ...(input.string !== undefined && { inputString: input.string }) }
    return {
      archiveId, revision, pitch, tick, move, atEnd: advance && !edit.next,
      change(draft, original) {
        // Lead-in audition uses a separate archive of these same bytes.
        if (original !== score && !sameGpXml(draft.doc, tree.doc))
          throw new Error('악보가 바뀌었습니다. 후보 음을 다시 선택하세요.')
        const verify = edit.change(draft, original)
        return reopened => {
          verify(reopened)
          const saved = noteAt(reopened.score, written)
          if (saved.realValue !== pitch || saved.beat.displayStart !== offset || saved.beat.graceType)
            throw new Error('다시 연 악보에서 후보 음이 달라졌습니다. 입력할 박을 확인하세요.')
        }
      },
    }
  }
  return { bars, state: (pos, sections = []) => cursor(pos, sections).state, insert }
}

export function writtenMusic(current) {
  if (!snapshots.has(current)) snapshots.set(current, project(current))
  return snapshots.get(current)
}
