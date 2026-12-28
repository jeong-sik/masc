// Leave a sounding note after a brush. At 120 BPM this is about 5 ms.
export const shortestNote = 10
export const defaultInterpretation = Object.freeze({ accent: 0, palm: 100, brush: 0, ring: false, mode: 'string' })
export const interpretationLimits = Object.freeze({
  accent: Object.freeze([0, 12]), palm: Object.freeze([25, 200]), brush: Object.freeze([-240, 240]),
})

export function interpretation(value) {
  if (!value || !Object.entries(interpretationLimits).every(([key, [lo, hi]]) =>
    Number.isInteger(value[key]) && value[key] >= lo && value[key] <= hi))
    throw new Error('강박(0~12 dB), 팜 뮤트(25~200%), 스트럼(-240~240틱)은 범위 안의 정수로 입력하세요.')
  if (typeof value.ring !== 'boolean' || !['string', 'key'].includes(value.mode))
    throw new Error('자동 울림을 켤지와 같은 현 또는 같은 음높이에서 멈출지 확인하세요.')
  const { accent, palm, brush, ring, mode } = value
  return { accent, palm, brush, ring, mode }
}

// Count written pulses, even when a swing or a grace shifts the attack.
// Four has a secondary accent halfway through. Compound meters group by
// threes. For other meters no grouping beyond the downbeat is assumed.
function strong(beat) {
  const master = beat.voice.bar.masterBar
  if (master.isFreeTime) return false
  const count = master.timeSignatureNumerator
  const group = count === 4 ? 2 : count >= 6 && count % 3 === 0 ? 3 : count
  const full = master.calculateDuration(false)
  const tick = beat.displayStart + (master.isAnacrusis ? full - master.calculateDuration() : 0)
  return tick >= 0 && tick < full && tick % (full / count * group) === 0
}

// Moving the start or end of a connected sound could detach its pitch
// wheel, alter a tie or overwrite an intentional release.
function canChangeTiming({ source: n, wheel }) {
  const b = n.beat
  return !wheel.steps.length && !n.hasBend && !n.vibrato && !n.isLetRing && !n.isStaccato &&
    !n.isHarmonic && !n.isLeftHandTapped && !n.isTieOrigin && !n.isTieDestination &&
    !n.isHammerPullOrigin && !n.isHammerPullDestination && !n.isSlurOrigin && !n.isSlurDestination &&
    !n.slideInType && !n.slideOutType && !n.slideOrigin && !b.graceGroup && !b.pickStroke &&
    !b.isLegatoOrigin && !b.isLegatoDestination && !b.hasWhammyBar && !b.vibrato &&
    !b.tap && !b.slap && !b.pop && !b.golpe && !b.fade
}

function strum(notes, playable, brush) {
  const direction = Math.sign(brush)
  const chords = new Map()
  let tick
  for (const note of notes) {
    if (!playable.has(note)) continue
    const { beat } = note.source
    if (beat.notes.length < 2) continue
    if (tick !== note.on) {
      chords.clear()
      tick = note.on
    }
    if (!chords.has(beat)) chords.set(beat, [])
    const chord = chords.get(beat)
    chord.push(note)
    // A partial chord has an explicit attack, a tie or another technique.
    if (chord.length !== beat.notes.length) continue
    const width = chord.reduce((span, n) => Math.min(span, n.off - tick - shortestNote), Math.abs(brush))
    if (width <= 0) continue
    chord.sort((a, b) => direction * (a.key - b.key))
    for (const [i, n] of chord.entries()) n.on += Math.round(width * i / (chord.length - 1))
  }
  notes.sort((a, b) => a.on - b.on)
}

// Walk backwards through the performed order. Rests belong to one voice
// across bar lines, while every voice can strike a string or key again.
function resonate(notes, playable, rests, end, mode) {
  const staves = new Map()
  function staffFor({ voice }) {
    const { staff } = voice.bar
    if (!staves.has(staff))
      staves.set(staff, { strings: new Map(), keys: new Map(), rests: new Map(), stop: end })
    return staves.get(staff)
  }
  const stops = rests.toSorted((a, b) => a.tick - b.tick)
  for (let right = notes.length; right > 0;) {
    const tick = notes[right - 1].on
    while (stops.length && stops.at(-1).tick > tick) {
      const { tick: when, beat } = stops.pop()
      if (beat.isEmpty) continue
      const staff = staffFor(beat)
      if (beat.deadSlapped) staff.stop = when
      else staff.rests.set(beat.voice.index, when)
    }
    let left = right - 1
    while (left > 0 && notes[left - 1].on === tick) left--
    // Simultaneous unisons share a future cutoff. Neither stops the other.
    for (let i = left; i < right; i++) {
      const note = notes[i]
      if (!playable.has(note)) continue
      const { beat, string } = note.source
      const staff = staffFor(beat)
      const next = mode === 'string' && string > 0 ? staff.strings.get(string) : staff.keys.get(note.key)
      const until = Math.min(staff.stop, next ?? end, staff.rests.get(beat.voice.index) ?? end)
      if (until > note.off) note.off = until
    }
    for (let i = left; i < right; i++) {
      const { source, key } = notes[i]
      if (!source) continue
      const staff = staffFor(source.beat)
      staff.keys.set(key, tick)
      if (source.string > 0) staff.strings.set(source.string, tick)
    }
    right = left
  }
}

// Input has already passed through soundNotes. An explicit note edit
// overrides the track, but its new attack can still stop an earlier sound.
export function interpretTrack(notes, rests, end, setting, sounds) {
  if (setting === undefined) return notes.slice()
  const { accent, palm, brush, ring, mode } = setting
  if (!accent && palm === defaultInterpretation.palm && !brush && !ring) return notes.slice()
  const boost = 10 ** (accent / 20)
  const playable = new Set()
  const result = notes.map(note => ({ ...note }))
  for (const note of result) {
    const n = note.source
    if (!n || sounds.has(n) || n.isPercussion || n.isDead || n.isGhost || n.isTrill || n.ornament) continue
    const b = n.beat
    if (b.graceType || b.brushType || b.hasRasgueado || b.isTremolo || b.deadSlapped) continue
    if (accent && !n.accentuated && strong(b)) note.velocity = Math.min(127, Math.round(note.velocity * boost))
    if (!canChangeTiming(note)) continue
    if (n.isPalmMute) note.off = note.on + Math.round((note.off - note.on) * palm / 100)
    else if (brush || ring) playable.add(note)
  }
  if (brush) strum(result, playable, brush)
  if (ring) resonate(result, playable, rests, end, mode)
  return result
}
