export const wheelCenter = 8192
const maximumVelocity = 127

// Channels can be shared only when their timed pitch curves are identical.
export function noteWheel(steps) {
  return steps.every(([, value]) => value === wheelCenter)
    ? { steps: [], text: '' } : { steps, text: JSON.stringify(steps) }
}

function moveWheel(wheel, at) {
  if (!wheel.steps.length) return wheel
  const steps = []
  for (const [tick, value] of wheel.steps) {
    // Shortening a note can place several samples at the same MIDI tick.
    // Keep the value that will be in force until the next sample.
    const when = at(tick)
    if (steps.at(-1)?.[0] === when) steps.pop()
    if (steps.at(-1)?.[1] !== value) steps.push([when, value])
  }
  return noteWheel(steps)
}

function mainNote(grace, settings) {
  const beat = grace.beat.graceGroup.beats.at(-1).nextBeat
  if (!beat || beat.voice !== grace.beat.voice || beat.graceType || !beat.notes.length) return
  if (beat.notes.length === 1) return beat.notes[0]
  for (const target of [grace.hammerPullDestination, grace.slideTarget, grace.tieDestination])
    if (target?.beat === beat) return target
  const sameString = grace.isStringed && beat.getNoteOnString(grace.string)
  if (sameString) return sameString
  if (grace.isPercussion) {
    const same = beat.notes.filter(n => n.percussionArticulation === grace.percussionArticulation)
    if (same.length === 1) return same[0]
  }
  if (!beat.notes.some(n => settings.has(n))) return
  // An unlinked grace can follow a whole chord if all its notes share a
  // single attack and edit. Do not guess which note a partial edit targets.
  const first = settings.get(beat.notes[0])
  if (first && !beat.brushType && !beat.hasRasgueado && beat.notes.every(n => {
    const row = settings.get(n)
    return row && row.duration === first.duration && row.offset === first.offset && row.db === first.db
  })) return beat.notes[0]
  throw new Error('꾸밈음이 화음의 어느 음에 연결되는지 확인할 수 없습니다. 화음 전체의 발음을 함께 바꿔 주세요.')
}

function moveNote(note, anchor, { offset, duration, db }) {
  // Round absolute boundaries relative to one attack. Rounding durations
  // separately can leave a gap or overlap between consecutive trill hits.
  const at = tick => anchor + offset + Math.round((tick - anchor) * duration / 100)
  const on = at(note.on), off = at(note.off)
  if (on < 0) throw new Error('음표나 꾸밈음이 곡 시작보다 앞섭니다. 시작 시점이나 길이를 조절하세요.')
  if (!Number.isSafeInteger(on) || !Number.isSafeInteger(off) || off <= on)
    throw new Error('음표의 발음 길이를 MIDI 틱으로 표현할 수 없습니다.')
  const velocity = Math.max(1, Math.min(maximumVelocity, Math.round(note.velocity * 10 ** (db / 20))))
  const wheel = offset === 0 && duration === 100 ? note.wheel : moveWheel(note.wheel, at)
  return { ...note, on, off, velocity, wheel }
}

// One alphaTab _generateNote call (strike) can emit a whole trill, tremolo,
// ornament or rasgueado. A repeat invokes it again with the same written
// source. Match each grace to that visit's actual main attack after swing.
export function soundNotes(notes, settings) {
  if (!settings.size) return notes
  const starts = new Map(), strikes = new Map()
  for (const note of notes) {
    const { source, on } = note, strike = note.strike ?? note
    if (!source || strikes.has(strike)) continue
    const main = source.beat.graceType ? mainNote(source, settings) : source
    if (!settings.has(main)) continue
    const visits = starts.get(source) ?? []
    strikes.set(strike, { main, visit: visits.length })
    visits.push(on)
    starts.set(source, visits)
  }
  if (!strikes.size) return notes
  const result = notes.map(note => {
    const attack = strikes.get(note.strike ?? note)
    if (!attack) return note
    const anchor = starts.get(attack.main)?.[attack.visit]
    if (anchor === undefined) throw new Error('꾸밈음에 이어지는 본음의 발음 시점을 확인할 수 없습니다.')
    return moveNote(note, anchor, settings.get(attack.main))
  })
  return result.sort((a, b) => a.on - b.on)
}
