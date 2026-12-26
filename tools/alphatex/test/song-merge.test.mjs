import test from 'node:test'
import assert from 'node:assert/strict'
import { isSameState, stepsAfterSave, stepsOnTop, stepTo, takenIn } from '../studio-web/song-merge.mjs'
import { fingering } from '../studio-web/score-draft.mjs'

const note = (id, tick, pitch) => ({ id, tick, duration: 240, pitch, velocity: 90 })
const bass = { id: 'track-0-0', name: 'Bass', channel: 0, notes: [note('a', 0, 40)] }
const lead = { id: 'lead', name: 'Lead', channel: 1, program: 80, notes: [note('h', 0, 84)] }
const played = (item, ...notes) => ({ ...item, notes: [...item.notes, ...notes] })
const state = (track, ...parts) => ({ tracks: [track], parts })
const only = (item, ...notes) => ({ ...item, notes })
const song = { id: 'song', kind: 'midi' }
const merged = (base, mine, theirs) => takenIn(song, base, mine, theirs)

test('merging never drops a new string choice when the other editor removes, retunes or moves its note', () => {
  const file = state(bass, lead)
  const chosen = fingering(file, lead, [{ id: 'h', string: 1 }])
  const incompatible = [state(bass), state(bass, only(lead)), state(bass, only(lead, note('h', 0, 40)))]
  for (const other of incompatible) {
    assert.equal(merged(file, chosen, other), undefined)
    assert.equal(merged(file, other, chosen), undefined)
  }
  const lower = state(bass, only(lead, note('h', 0, 70)))
  assert.deepEqual(merged(file, lower, chosen), { ...lower, sheet: chosen.sheet })
  assert.deepEqual(merged(file, chosen, lower), { ...lower, sheet: chosen.sheet })
})

test('what two editors changed at once is all in the merged song', () => {
  const theirs = played(bass, note('k', 480, 41))
  assert.deepEqual(merged(state(bass), state({ ...bass, sound: { level: 70 } }), state(theirs)), state({ ...theirs, sound: { level: 70 } }))
  assert.deepEqual(merged(state(bass, lead), state(bass, { ...lead, level: 70 }), state(theirs, lead)), state(theirs, { ...lead, level: 70 }))
  // A part taken away here stays away.
  assert.deepEqual(merged(state(bass, lead), state(bass), state(theirs, lead)), state(theirs))
  // A new part of both, as after a save whose answer was lost, holds the notes of both.
  const both = merged(state(bass), state(bass, played(lead, note('m', 480, 85))), state(bass, played(lead, note('k', 960, 86))))
  assert.deepEqual(both.parts[0].notes.map(({ id }) => id).sort(), ['h', 'k', 'm'])
})

test('a tie whose save lost its answer goes together with itself', () => {
  const [a] = bass.notes, tied = { ...a, duration: 480 }, theirs = state(only(bass, tied, note('k', 960, 41)))
  const file = state(played(bass, note('b', 240, 40)))
  assert.equal(merged(file, state(only(bass, tied)), theirs), theirs)
  const louder = { ...tied, velocity: 120 }
  assert.deepEqual(merged(file, state(only(bass, louder)), theirs), state(only(bass, louder, theirs.tracks[0].notes[1])))
  // So does a new note, which was changed since.
  const put = note('new', 960, 45), softer = { ...put, velocity: 50 }
  assert.deepEqual(merged(state(bass), state(played(bass, softer)), state(played(bass, put, note('k', 1440, 41)))), state(played(bass, softer, note('k', 1440, 41))))
})

test('a part that one editor took away while the other changed it is left to the musician', () => {
  const changed = state(bass, played(lead, note('m', 480, 85)))
  assert.equal(merged(state(bass, lead), changed, state(bass)), undefined)
  assert.equal(merged(state(bass, lead), state(bass), changed), undefined)
  // Both can take it away.
  const louder = { ...bass, sound: { level: 70 } }
  assert.deepEqual(merged(state(bass, lead), state(louder), state(played(bass, note('k', 480, 41)))), state({ ...louder, notes: played(bass, note('k', 480, 41)).notes }))
})

test('a note that was changed here and taken away there is left to the musician', () => {
  const a = bass.notes[0], h = lead.notes[0]
  // A Keeper gives a note another pitch by putting a new one in its place.
  const theirs = state(only(bass, note('k', 0, 45)), only(lead, note('l', 0, 86)))
  for (const mine of [state(only(bass, { ...a, velocity: 120 }), lead), state(only(bass, { ...a, tick: 480 }), lead),
    state(bass, only(lead, { ...h, duration: 480 }))]) assert.equal(merged(state(bass, lead), mine, theirs), undefined)
  // What was left alone here does not hold it up.
  assert.deepEqual(merged(state(bass, lead), state(played(bass, note('m', 480, 41)), lead), theirs),
    state(only(bass, note('k', 0, 45), note('m', 480, 41)), theirs.parts[0]))
})

test('two new lines in place of one note are left to the musician', () => {
  assert.equal(merged(state(bass), state(only(bass, note('m', 0, 45))), state(only(bass, note('k', 120, 47)))), undefined)
  // The save left the note and put another one beside it, or one is put elsewhere, so both can stay.
  assert.deepEqual(merged(state(bass), state(only(bass, note('m', 0, 45))), state(played(bass, note('k', 0, 47)))),
    state(only(bass, note('k', 0, 47), note('m', 0, 45))))
  assert.deepEqual(merged(state(bass), state(only(bass, note('m', 480, 45))), state(only(bass, note('k', 120, 47)))),
    state(only(bass, note('k', 120, 47), note('m', 480, 45))))
  // What sounded with it before is not in its place, also when it is shorter now.
  const chord = played(bass, note('c', 0, 47)), rest = chord.notes[1], shorter = { ...rest, duration: 120 }
  assert.deepEqual(merged(state(chord), state(only(bass, shorter)), state(only(bass, rest, note('k', 120, 45)))), state(only(bass, shorter, note('k', 120, 45))))
})

test('a note can take the key of one that was taken away for it', () => {
  const later = note('m', 120, 40)
  assert.deepEqual(merged(state(bass), state(only(bass, later)), state({ ...bass, sound: { level: 70 } })), state({ ...only(bass, later), sound: { level: 70 } }))
})

test('a Keeper that is asked again after an undo puts the second try in place of the first', () => {
  const [a] = bass.notes, last = note('z', 960, 43), piece = only(bass, a, last)
  const line = (...pitches) => pitches.map((pitch, index) => note('k' + pitch, index * 240, pitch))
  // `first` came in and was undone, back to `before`. Then `second` was saved in its place.
  const asked = (before, first, second) => {
    const { past: [undone] } = stepsOnTop({ past: [stepTo(before)], future: [] }, song, before, first)
    assert.equal(takenIn(song, first, undone(), second), second)
  }
  asked(state(bass), state({ ...bass, sound: { program: 38 } }), state({ ...bass, sound: { program: 40 } }))
  asked(state(bass, lead), state(bass, { ...lead, level: 120 }), state(bass, { ...lead, level: 110 }))
  asked(state(bass), state(only(bass, note('k', 0, 45))), state(only(bass, note('l', 0, 40))))
  asked(state(bass), state(only(bass)), state(only(bass, note('k', 120, 33))))
  asked(state(bass, lead), state(bass), state(bass, { ...lead, level: 50 }))
  asked(state(piece), state(only(bass, ...line(33, 36, 38), last)), state(only(bass, ...line(40, 43, 45), last)))
  asked(state(piece), state(only(bass, ...line(33))), state(only(bass, ...line(40))))
  // It went on from the first, and left some of that as it was.
  const filled = played(bass, note('k', 480, 41), note('l', 720, 43)), [, k, l] = filled.notes, louder = (...notes) => notes.map(item => ({ ...item, velocity: 120 }))
  asked(state(bass), state(filled), state(only(bass, a, note('n', 480, 45), l)))
  asked(state(bass), state(filled), state(only(bass, a, ...louder(k), l)))
  asked(state(piece), state(only(bass, ...louder(a, last))), state(only(bass, a, ...louder(last))))
  asked(state(bass), state(only(bass, { ...a, duration: 120 })), state(only(bass, { ...a, duration: 120 }, note('k', 120, 45))))
  // An edit made here stays on top of the second try.
  const mine = { ...state(only(bass, a, ...louder(last))), base: state(piece) }
  assert.deepEqual(takenIn(song, state(only(bass, ...line(33), last)), mine, state(only(bass, ...line(40), last))).tracks, [only(bass, ...line(40), ...louder(last))])
})

test('what was undone stays undone where a save leaves it alone', () => {
  const first = { ...played(bass, note('k', 480, 41)), sound: { program: 38 } }, undone = (before, file, saved, next) =>
    assert.deepEqual(takenIn(song, file, { ...before, base: before }, saved), { ...next, base: next })
  undone(state(bass), state(first), state(first, lead), state(bass, lead))
  undone(state(bass), state(first), state(played(first, note('l', 960, 43))), state(played(bass, note('l', 960, 43))))
  // Only the sound was changed again, or only one of the parts.
  undone(state(bass), state(first), state({ ...first, sound: { program: 40 } }), state({ ...bass, sound: { program: 40 } }))
  undone(state(bass), state(first, lead), state(first, { ...lead, level: 50 }), state(bass, { ...lead, level: 50 }))
  undone(state(bass, lead), state(first, { ...lead, level: 50 }), state(first), state(bass))
})

test('undoing the edits that a save waits for brings all of the save in', () => {
  const before = state(bass), first = played(bass, note('k', 480, 41)), saved = state(only(first, note('l', 0, 45), first.notes[1]))
  // The first save came in on top of an edit, which the second does not go together with.
  const edited = state(only(bass, { ...bass.notes[0], velocity: 120 }), lead), waited = state(played(edited.tracks[0], first.notes[1]), lead)
  assert.equal(takenIn(song, state(first), waited, saved), undefined)
  assert.equal(takenIn(song, state(first), { ...before, base: before }, saved, waited), saved)
  // The edits had left an earlier save out, which comes in too.
  const [redone] = stepsOnTop({ past: [], future: [stepTo(state(played(bass, note('m', 500, 41), note('n', 980, 45))))] }, song, before, state(first)).future
  const last = state(played(first, note('o', 960, 45)))
  assert.equal(takenIn(song, state(first), redone(), last), undefined)
  assert.equal(takenIn(song, state(first), state(first), last, redone()), last)
  // What was undone in other tracks before the wait stays undone.
  const keys = { id: 'track-1-1', name: 'Keys', channel: 1, notes: [note('t', 0, 72)] }, louder = { ...lead, level: 50 }
  const band = (bass, keys, lead) => ({ tracks: [bass, keys], parts: [lead] }), brighter = only(keys, note('u', 0, 76))
  const undone = band(bass, keys, lead), left = { ...undone, base: undone, lacking: band(first, keys, louder) }
  const all = band(last.tracks[0], keys, louder)
  assert.deepEqual(takenIn(song, band(first, brighter, louder), { ...undone, base: undone }, band(last.tracks[0], brighter, louder), left), { ...all, base: all })
})

test('a volume that was undone before a save began to wait stays undone, also in a part that lacked an earlier one', () => {
  const riff = { id: 'native-riff', kind: 'phrase' }, at = (level, ...notes) => ({ tracks: [], parts: [{ ...only(lead, ...notes), level }] })
  const file = at(100), softer = at(70), k = note('k', 0, 60), saved = at(70, k), last = at(70, k, note('o', 480, 60))
  const edited = { ...at(100, note('m', 20, 60), note('n', 500, 60)), base: file }
  const waited = stepsOnTop({ past: [], future: [stepTo(edited)] }, riff, softer, saved).future[0]()
  assert.equal(takenIn(riff, saved, waited, last), undefined)
  assert.deepEqual(takenIn(riff, saved, takenIn(riff, softer, { ...file, base: file }, saved), last, waited).parts, at(100, k, note('o', 480, 60)).parts)
})

test('what was undone when a save began to wait and is redone since does not come back with it', () => {
  // The Keeper took the last note away. The redo has that, and the note is gone that the save did not go together with.
  const [a] = bass.notes, last = note('new:z', 960, 43), louder = { ...a, velocity: 120 }
  const waited = { ...state(only(bass, louder, last)), base: state(only(bass, a, last)) }, saved = state(only(bass, note('k', 0, 45)))
  assert.equal(takenIn(song, state(bass), waited, saved), undefined)
  assert.equal(takenIn(song, state(bass), state(only(bass)), saved, waited), saved)
})

test('a note that is redone after a save keeps its place beside one that was moved from there', () => {
  // The musician put a note in and moved it, and the Keeper put its own in the place that was free then.
  // Both were undone and the note was saved, which took the Keeper's away. Then all was redone.
  const [a] = bass.notes, moved = state(only(bass, { ...a, tick: 480 })), empty = state(only(bass)), theirs = state(only(bass, note('k', 0, 40)))
  const present = takenIn(song, empty, moved, theirs), { past: [undone] } = stepsOnTop({ past: [stepTo(state(bass))], future: [] }, song, empty, theirs)
  const { future: [redone] } = stepsAfterSave({ past: [], future: [stepTo(present)] }, song, theirs, state(bass), undone())
  const { tracks: [{ sound, notes }] } = takenIn(song, state(bass), redone(), state({ ...bass, sound: { level: 70 } }))
  assert.deepEqual([sound, notes.map(({ tick }) => tick).sort()], [{ level: 70 }, [0, 480]])
})

test('a note that came back and was edited since is an edit', () => {
  // The Keeper took a note away. The musician undid that and moved the note, and the Keeper put in another.
  const [a] = bass.notes, z = note('z', 960, 43), file = state(only(bass, z)), before = state(only(bass, a, z)), y = note('y', 0, 45)
  const moved = { ...state(only(bass, { ...a, tick: 480 }, z)), base: before }, saved = state(only(bass, z, y))
  assert.deepEqual(takenIn(song, file, moved, saved).tracks[0].notes, [z, y, { ...a, tick: 480 }])
  assert.deepEqual(takenIn(song, file, moved, state(only(bass, z, { ...y, tick: 480 }))).tracks[0].notes, [z, { ...y, tick: 480 }, { ...a, tick: 480 }])
  assert.equal(takenIn(song, file, moved, state(only(bass, z, { ...y, tick: 500, pitch: a.pitch }))), undefined)
  // One that was left where it came back makes way.
  const left = state(only(bass, z, y))
  assert.equal(takenIn(song, file, { ...before, base: before }, left), left)
  // Of two that came back it is only that one, also where the Keeper had put a first try in their place.
  const louder = { ...z, velocity: 120 }
  for (const first of [[], [note('k', 0, 47)]]) assert.deepEqual(takenIn(song, state(only(bass, ...first)), { ...state(only(bass, a, louder)), base: before }, state(only(bass, y))),
    { ...state(only(bass, y, louder)), base: state(only(bass, y, z)) })
  // The Keeper's next try has that one too.
  const next = [y, note('n', 960, 43)]
  assert.deepEqual(takenIn(song, state(only(bass, note('k', 0, 47))), { ...state(only(bass, a, louder)), base: before }, state(only(bass, ...next))),
    { ...state(only(bass, y, { ...louder, id: 'n' })) })
  // A line that was put here in place of one that came back is left to the musician, as any two are for one note.
  assert.equal(takenIn(song, state(only(bass, note('k', 0, 47))), { ...state(only(bass, note('m', 0, 43))), base: state(bass) }, state(only(bass, y))), undefined)
  // One that the file has makes way to where it is there, and the edit goes with it.
  const higher = { ...a, pitch: 45 }, low = note('l', 0, a.pitch)
  assert.deepEqual(takenIn(song, state(only(bass, higher)), { ...state(only(bass, { ...a, velocity: 120 })), base: state(bass) }, state(only(bass, higher, low))),
    state(only(bass, { ...higher, velocity: 120 }, low)))
})

test('of two that meet on one channel the one that was undone makes way, whichever comes first', () => {
  // The Keeper took a note of each track away, and both came back. Another one of the keys went to the key of the bass here, and in the save to its time.
  const [a] = bass.notes, b = note('b', 480, 41), c = note('c', 960, 45), keys = { ...bass, id: 'track-1-0', name: 'Keys' }, earlier = { ...b, tick: 0 }
  for (const inOrder of [items => items, items => items.toReversed()]) {
    const at = (first, second) => ({ tracks: inOrder([only(bass, ...first), only(keys, ...second)]), parts: [] })
    const here = { ...at([a], [{ ...b, pitch: a.pitch }, c]), base: at([a], [b, c]) }
    assert.deepEqual(takenIn(song, at([], [b]), here, at([], [earlier])), { ...at([], [{ ...earlier, pitch: a.pitch }, c]), base: at([], [earlier, c]) })
    // So do two parts, one of which was given the kit of the file here.
    const kit = { id: 'kit', name: 'Kit', channel: 9 }, own = { ...kit, id: 'own', program: 8 }
    const parts = (first, own, second) => ({ tracks: [], parts: inOrder([only(kit, ...first), only(own, ...second)]) }), { program: _, ...plain } = own, hit = { ...a, pitch: b.pitch }
    assert.deepEqual(takenIn(song, parts([], own, [b]), { ...parts([hit], plain, [b, c]), base: parts([hit], own, [b, c]) }, parts([], own, [earlier])),
      { ...parts([], plain, [earlier, c]), base: parts([], own, [earlier, c]) })
    // The save gives it that kit, and one of its notes is where the other part has one. That note was edited here since it came back, or since only its key did.
    const [inFile, back] = [{ ...b, tick: 0, pitch: 50 }, { ...b, tick: 0, pitch: 45 }], edited = { ...back, pitch: hit.pitch }
    for (const file of [[], [inFile]]) assert.deepEqual(takenIn(song, parts([], own, file), { ...parts([hit], own, [edited, c]), base: parts([hit], own, [back, c]) }, parts([], plain, file)),
      { ...parts([], plain, [edited, c]), base: parts([], plain, [back, c]) })
  }
})

test('a note that a save puts back is the one that was undone here', () => {
  const [a] = bass.notes, before = state(bass), moved = state(only(bass, { ...a, tick: 480 })), gone = state(only(bass)), louder = state(only(bass, { ...a, velocity: 120 }))
  // The Keeper took a note away and took that back.
  const { past, future } = stepsOnTop({ past: [stepTo(before), stepTo(moved)], future: [stepTo(moved), stepTo(louder)] }, song, before, gone)
  const steps = stepsOnTop({ past, future }, song, gone, before)
  assert.equal(steps.past[0](), before)
  assert.deepEqual([steps.past[1], ...steps.future].map(step => step()), [moved, moved, louder])
  // What else was undone in the track stays undone. Of two notes that are written twice there is one for each.
  const twice = only(bass, a, note('b', 480, 41), note('c', 480, 41)), file = state({ ...played(only(bass, a), note('k', 960, 45)), sound: { level: 70 } })
  const undone = stepsOnTop({ past: [stepTo(state(twice))], future: [] }, song, state(twice), file).past[0]()
  const back = state({ ...played(twice, note('k', 960, 45)), sound: { level: 70 } })
  const both = takenIn(song, file, undone, back)
  assert.deepEqual(both.tracks, [twice])
  assert.deepEqual(both.base, state(twice))
  // So is one that both put in.
  const put = tick => state(played(bass, note('m', tick, 41))), theirs = state(played(bass, note('k', 480, 41)))
  assert.equal(merged(before, put(480), theirs), theirs)
  assert.equal(merged(before, put(500), theirs), undefined)
  // Of two alike that came back it is the one that was not changed since.
  const [first, second, k] = ['b', 'c', 'k'].map(id => note(id, 480, 41)), raised = { ...first, pitch: 45 }
  assert.deepEqual(takenIn(song, gone, { ...state(only(bass, raised, second)), base: state(only(bass, first, second)) }, state(only(bass, k))),
    { ...state(only(bass, k, raised)), base: state(only(bass, k, first)) })
  // Both of them were changed since.
  const l = note('l', 480, 41), higher = { pitch: 47 }
  assert.deepEqual(takenIn(song, gone, { ...state(only(bass, raised, { ...second, ...higher })), base: state(only(bass, first, second)) }, state(only(bass, k, l))),
    state(only(bass, { ...k, pitch: raised.pitch }, { ...l, ...higher })))
  // Of a chord only one is put back. That is no second try, and the other one stays.
  const chord = [a, note('e', 0, 44)], one = state(only(bass, note('k', 0, 44))), whole = state(only(bass, ...one.tracks[0].notes, a))
  assert.deepEqual(takenIn(song, gone, { ...state(only(bass, ...chord)), base: state(only(bass, ...chord)) }, one), { ...whole, base: whole })
  // The save has one as it was and one as it is here now.
  const all = state(only(bass, k, note('l', 480, raised.pitch)))
  assert.equal(takenIn(song, gone, { ...state(only(bass, raised)), base: state(only(bass, first)) }, all), all)
  // One went to where another was, which was taken away or went on itself. The save has all of them as they were.
  const line = (id, by, count = 4) => Array.from({ length: count }, (_, index) => note(id + index, (index + by) * 240, 41))
  const edited = (...notes) => ({ ...state(only(bass, ...notes)), base: state(only(bass, ...line('b', 0))) }), again = state(only(bass, ...line('k', 0)))
  assert.deepEqual(takenIn(song, gone, edited(...line('b', 1)), again), state(only(bass, ...line('k', 1))))
  assert.deepEqual(takenIn(song, gone, edited(...line('b', 1, 3)), again), state(only(bass, ...line('k', 1, 3))))
})

test('an ID that the file uses again is of another note', () => {
  const pads = only({ ...lead, id: 'pads', channel: 2 }, note('note-1', 0, 72)), file = (...notes) => ({ tracks: [], parts: [only(lead, ...notes), pads] })
  const before = file(note('note-1', 0, 60)), { past: [undone] } = stepsOnTop({ past: [stepTo(before)], future: [] }, song, before, file())
  assert.deepEqual(takenIn(song, file(), undone(), file(note('note-1', 480, 65))).parts[0].notes.map(({ tick, pitch }) => [tick, pitch]), [[480, 65], [0, 60]])
})

test('a track that a save put in or took away is known by its ID', () => {
  // A caller of the API can put notes on another channel of a track, which is a track of its own while they are there.
  const track = (id, channel, ...notes) => ({ id, name: id, channel, notes: notes.map(item => ({ ...item, port: 0, channel })) }), tracks = (...tracks) => ({ tracks, parts: [] })
  const [a, b, c] = [track('track-0-0', 0, note('a', 0, 60)), track('track-0-1', 1, note('b', 0, 64)), track('track-1-0', 0, { ...note('c', 480, 60), duration: 0 })]
  const old = tracks(a), saved = tracks(a, b, only(c, { ...c.notes[0], velocity: 100 }))
  assert.deepEqual(takenIn(song, tracks(a, b, c), { ...old, base: old }, saved).tracks, [a, saved.tracks[2]])
  const { past: [undone] } = stepsOnTop({ past: [stepTo(tracks(a, b))], future: [] }, song, tracks(a, b), old)
  assert.deepEqual(undone().tracks.map(({ id, notes }) => [id, notes.length]), [['track-0-0', 1], ['track-0-1', 1]])
  // A state can have them in another order than the file.
  const next = tracks(a, c)
  assert.equal(stepsOnTop({ past: [stepTo(tracks(c, a))], future: [] }, song, tracks(a, b, c), next).past[0](), next)
})

test('a step that a save does not go together with lacks it only while it is there', () => {
  const file = state(bass), saved = state(played(bass, note('k', 480, 41))), edited = state(played(bass, note('m', 500, 41)))
  const first = stepsOnTop({ past: [], future: [stepTo(edited)] }, song, file, saved)
  assert.ok(first.future[0]().lacking)
  const more = stepsOnTop(first, song, saved, state(played(saved.tracks[0], note('l', 1920, 45))))
  assert.ok(more.future[0]().lacking)
  // The Keeper took its note away again.
  const second = stepsOnTop(first, song, saved, state(bass))
  assert.deepEqual(second.future[0](), edited)
  // The same where something else stays undone in the step.
  const keys = { id: 'track-1-1', name: 'Keys', channel: 1, notes: [note('t', 0, 72)] }, brighter = only(keys, note('u', 0, 76))
  const tracks = (...tracks) => ({ tracks, parts: [] }), undone = { ...tracks(edited.tracks[0], keys), base: tracks(bass, keys) }
  const third = stepsOnTop({ past: [], future: [stepTo(undone)] }, song, tracks(bass, brighter), tracks(saved.tracks[0], brighter))
  assert.ok(third.future[0]().lacking)
  const fourth = stepsOnTop(third, song, tracks(saved.tracks[0], brighter), tracks(played(bass, note('l', 1920, 45)), brighter))
  assert.deepEqual(fourth.future[0](), { ...tracks(played(bass, note('l', 1920, 45), edited.tracks[0].notes[1]), keys), base: tracks(played(bass, note('l', 1920, 45)), keys) })
  // Of two saves that a step leaves out, only the second was taken away again.
  const files = [tracks(bass, keys), tracks(saved.tracks[0], keys), tracks(saved.tracks[0], played(keys, note('v', 480, 76))), tracks(saved.tracks[0], keys)]
  let steps = { past: [], future: [stepTo(tracks(edited.tracks[0], played(keys, note('w', 500, 76))))] }
  const left = files.slice(1).map((next, i) => {
    steps = stepsOnTop(steps, song, files[i], next)
    return steps.future[0]().lacking
  })
  assert.deepEqual(left, files.slice(1))
})

test('a step goes on lacking a save when the state before it, which has it, is saved', () => {
  // The musician put a note in the place of the last one, and then another. The Keeper took the last one away too, and put one where that other is.
  const file = state(played(bass, note('b', 960, 43))), saved = state(played(bass, note('k', 1440, 50)))
  const mine = state(played(bass, note('m', 1000, 43))), later = state(played(mine.tracks[0], note('n', 1460, 50)))
  const { future } = stepsOnTop({ past: [], future: [stepTo(later)] }, song, file, saved)
  const taken = takenIn(song, file, mine, saved), { future: [step] } = stepsAfterSave({ past: [], future }, song, saved, taken, taken)
  assert.ok(step().lacking)
  assert.deepEqual(step().tracks, later.tracks)
})

test('what was saved is no edit any more, in what undo and redo lead to', () => {
  const tuned = (sound) => state({ ...bass, sound }), low = tuned({ program: 38 }), wide = tuned({ program: 38, pan: 0 }), saved = tuned({ program: 40, pan: 0 })
  // Two edits, of which the second was undone before the save, and then the other way round.
  const { future: [redone] } = stepsAfterSave({ past: [], future: [stepTo(wide)] }, song, state(bass), low, low)
  assert.deepEqual(takenIn(song, low, redone(), tuned({ program: 40 })), saved)
  const { past: [undone] } = stepsAfterSave({ past: [stepTo(low)], future: [] }, song, state(bass), wide, wide)
  assert.deepEqual(takenIn(song, wide, undone(), saved).tracks, tuned({ program: 40 }).tracks)
})

test('a later state goes on lacking a part that a save here changed', () => {
  // The Keeper added a part. It is undone in the later state, which has one with other notes in its place.
  const file = state(bass, lead), louder = state(bass, { ...lead, level: 120 }), later = { ...state(bass, only(lead, note('m', 960, 84))), base: state(bass), lacking: file }
  const { future: [step] } = stepsAfterSave({ past: [], future: [stepTo(later)] }, song, file, louder, louder)
  assert.deepEqual(step().lacking, louder)
})

test('an earlier state lacks after a save only what the file still has', () => {
  const [a] = bass.notes, z = note('z', 960, 43), soft = { ...z, velocity: 50 }, k = note('k', 480, 41)
  const at = (velocity, ...notes) => state(only(bass, { ...a, velocity }, ...notes)), file = at(90, soft, k)
  // The first note got louder here twice. The Keeper's save, a softer last note and a new one, had been left out the first time.
  const earlier = { ...at(100, z), base: at(90, z), lacking: at(90, soft, k) }
  const after = (saved, mine) => stepsAfterSave({ past: [stepTo(earlier)], future: [] }, song, file, saved, mine).past[0]()
  // It has come in since, and the last note was taken away before the save. An undo brings that back with a new ID.
  const back = after(at(110, k), at(110, k)), [, { id }] = back.tracks[0].notes
  assert.deepEqual(back, { ...at(100, { ...z, id }), base: at(100, { ...z, id }), lacking: at(100, k, { ...soft, id }) })
  // It was left out of what was saved too.
  const mine = at(110, { ...z, velocity: 70 })
  assert.deepEqual(after(mine, { ...mine, base: at(90, z), lacking: earlier.lacking }), { ...at(100, z), base: at(100, z) })
})

test('what the file holds is no edit, also after a save whose answer was lost', () => {
  // Two notes were moved one after the other, and the save of that came in like one from elsewhere. The second move was undone.
  const [a] = bass.notes, z = note('z', 960, 43), moved = { ...a, pitch: 42 }, first = state(only(bass, moved, z)), saved = state(only(bass, moved, { ...z, pitch: 45 }))
  const { past: [undone] } = stepsOnTop({ past: [stepTo(first)], future: [] }, song, state(only(bass, a, z)), saved)
  assert.deepEqual(undone(), { ...first, base: first })
  const low = { ...bass, sound: { program: 38 } }, wide = { ...bass, sound: { program: 38, pan: 0 } }
  assert.deepEqual(stepsOnTop({ past: [stepTo(state(low))], future: [] }, song, state(bass), state(wide)).past[0](), { ...state(low), base: state(low) })
  // So is a note that was put in, moved, and moved on after the save.
  const put = tick => state(played(bass, note('new:m', tick, 41))), later = { ...put(720), base: put(480) }
  assert.deepEqual(takenIn(song, state(bass), later, put(600)), put(720))
  // Another one that the save put there is not that note.
  assert.equal(takenIn(song, state(bass), later, state(played(bass, ...put(480).tracks[0].notes.slice(1), note('k', 720, 41)))), undefined)
  // Nor is one that came back to where the saved one is now, and was moved on.
  const [, m] = put(480).tracks[0].notes, back = { ...m, id: 'b' }, on = { ...back, tick: 960 }
  assert.deepEqual(takenIn(song, state(bass), { ...state(played(bass, m, on)), base: state(played(bass, back)) }, put(480)),
    { ...state(played(bass, m, on)), base: state(played(bass, m, back)) })
  // So is what both changed alike in a note, where the save changed more of it. The Keeper can take the note away then.
  const { past: [softer] } = stepsOnTop({ past: [stepTo(state(only(bass, moved)))], future: [] }, song, state(bass), state(only(bass, { ...moved, velocity: 120 })))
  assert.deepEqual(softer().base, state(only(bass, moved)))
  // So the Keeper can put another one in place of the first.
  const theirs = state(only(bass, note('k', 0, 40), saved.tracks[0].notes[1])), next = state(only(bass, theirs.tracks[0].notes[0], z))
  assert.deepEqual(takenIn(song, saved, undone(), theirs), { ...next, base: next })
  // The Keeper put a note beside one that came back and was saved so. That is no second try, and what else came back stays.
  const both = state(only(bass, a, z)), beside = state(only(bass, a, note('k', 0, 45))), all = state(only(bass, ...beside.tracks[0].notes, z))
  assert.deepEqual(takenIn(song, state(only(bass)), { ...both, base: both }, beside), { ...all, base: all })
})

test('what a save here left out is no edit when it is redone', () => {
  const before = state(bass), first = state(only(bass, { ...bass.notes[0], velocity: 120 })), second = state(only(bass, { ...bass.notes[0], velocity: 100 }))
  // The musician undid what the Keeper did, saved that and did it again.
  const { future: [redone] } = stepsAfterSave({ past: [], future: [stepTo(first)] }, song, first, before, { ...before, base: before })
  assert.equal(takenIn(song, before, redone(), second), second)
  // The save changed a note that is gone in the later step.
  const { future: [later] } = stepsAfterSave({ past: [], future: [stepTo({ ...state(bass), base: state(only(bass)) })] }, song, before, first, first)
  assert.deepEqual(later().tracks, [bass])
  // The save has the first of two edits of a note, and not a note that the Keeper put in between. The Keeper changes the edited one.
  const at = (values, ...notes) => state(only(bass, { ...bass.notes[0], ...values }, ...notes)), k = note('k', 480, 41), mine = { ...at({ velocity: 100 }), base: before }
  const { future: [both] } = stepsAfterSave({ past: [], future: [stepTo({ ...at({ velocity: 110 }, k), base: at({}, k) })] }, song, at({}, k), at({ velocity: 100 }), mine)
  const { tracks: [{ notes }] } = takenIn(song, at({ velocity: 100 }), both(), at({ velocity: 100, duration: 120 }))
  assert.deepEqual(notes.map(({ tick, velocity, duration }) => [tick, velocity, duration]), [[0, 110, 120], [480, 90, 240]])
})

test('notes that are the same in everything are known by how many there are', () => {
  const alike = (prefix, count) => state(only(bass, ...Array.from({ length: count }, (_, i) => note(prefix + i, 0, 40))))
  const back = alike('a', 3000), saved = alike('k', 1500)
  assert.equal(merged(alike('f', 0), { ...back, base: back }, saved), saved)
})

test('a drum part on the channel of the file is another one than with a volume of its own', () => {
  // The file can set another volume for its channel, which the part has until it gets its own.
  const drums = { id: 'drums', name: 'Drums', channel: 9, notes: [note('d', 0, 38)] }, loud = { ...drums, level: 100 }
  const file = state(bass, drums), other = state(played(bass, note('k', 480, 45)), drums)
  assert.deepEqual(merged(file, state(bass, loud), other), state(other.tracks[0], loud))
  const { past: [undone] } = stepsAfterSave({ past: [stepTo(file)], future: [] }, song, file, state(bass, loud), state(bass, loud))
  assert.deepEqual(undone().parts, [drums])
  const { past: [level] } = stepsAfterSave({ past: [stepTo(state(bass, loud))], future: [] }, song, file, state(bass, { ...drums, pan: 30 }), state(bass, { ...drums, pan: 30 }))
  assert.ok(isSameState(level().base, state(bass, loud)))
  // Back on the kit of the file, but as loud as it was with its own, it is not as loud as the file has its channel.
  const kit = { ...drums, program: 8 }, softer = { ...bass, sound: { level: 70 } }
  assert.deepEqual(merged(state(bass, kit), state(bass, loud), state(softer, kit)), state(softer, { ...loud, pan: 64 }))
  // A part with an instrument has the neutral volume where none is set, which a phrase file writes down.
  const phrase = { id: 'native-song', kind: 'phrase' }, written = { ...lead, level: 100, pan: 64 }, saved = { tracks: [], parts: [{ ...written, level: 70 }] }
  assert.equal(takenIn(phrase, { tracks: [], parts: [written] }, { tracks: [], parts: [lead] }, saved), saved)
})

test('a phrase file is not left without a part', () => {
  const file = (...parts) => ({ tracks: [], parts }), pads = { ...lead, id: 'pads' }
  const riff = { id: 'riff', kind: 'phrase' }, saved = file(pads)
  assert.equal(takenIn(riff, file(lead, pads), file(lead), saved), undefined)
  assert.equal(takenIn(riff, file(lead, pads), { ...file(lead), base: file(lead) }, saved), saved)
})

test('only what a save has no room for is as it was saved, the rest stays undone', () => {
  const undone = (info, file, before, saved) => takenIn(info, file, { ...before, base: before }, saved)
  // The part that an undo brought back would share its channel with the new one.
  const file = (...parts) => ({ tracks: [], parts }), pads = { ...lead, id: 'pads', channel: 2 }, louder = { ...pads, level: 110 }, horn = { ...lead, id: 'horn' }
  assert.deepEqual(undone({ id: 'native-riff', kind: 'phrase' }, file(louder), file(lead, pads), file(louder, horn)).parts, [pads, horn])
  // The bass that an undo brought back would fall on the new note of the keys. The volume that it had can stay.
  const keys = { ...bass, id: 'track-1-0', notes: [note('h', 0, 84)] }, tracks = (...items) => ({ tracks: items, parts: [] })
  const revoiced = only(bass, note('k', 0, 45)), brighter = only(keys, { ...keys.notes[0], velocity: 120 })
  const deeper = { ...revoiced, sound: { level: 120 } }
  assert.deepEqual(undone(song, tracks(deeper, brighter), tracks(bass, keys), tracks(deeper, played(brighter, note('l', 0, 40)))).tracks, [revoiced, played(keys, note('l', 0, 40))])
  // Without the sound that an undo took from it, the part would play on the channel of the kit, and there on one of its notes.
  const kitTrack = notes => ({ id: 'track-0-9', name: 'Kit', channel: 9, notes }), hit = { ...note('n', 0, 38), port: 0, channel: 9 }
  const drums = { id: 'drums', name: 'Drums', channel: 9, notes: [note('d', 0, 38)] }, own = { ...drums, program: 8 }, saved = state(kitTrack([hit]), own)
  assert.equal(undone(song, state(kitTrack([]), own), state(kitTrack([]), drums), saved), saved)
  // Of two that only together have no room, one stays undone.
  const empty = only(drums), beaten = state(kitTrack([]), { ...own, notes: [note('b', 0, 38)] })
  assert.deepEqual(undone(song, state(kitTrack([]), only(own)), state(kitTrack([hit]), empty), beaten).parts, [{ ...empty, notes: [note('b', 0, 38)] }])
})

test('a new part and a note of no length that came in do not share a key', () => {
  const hit = { ...note('hit', 0, 38), port: 0, channel: 9 }, drums = { id: 'drums', name: 'Drums', channel: 9, notes: [hit] }
  const kit = { id: 'track-0-9', name: 'Kit', channel: 9, notes: [] }
  assert.equal(merged(state(kit), state(kit, drums), state(only(kit, { ...hit, id: 'zero', tick: 120, duration: 0 }))), undefined)
})

test('two edits of one recording go together only where they are the same', () => {
  const take = { id: 'take', kind: 'audio' }, edit = values => ({ audioEdit: { startFrame: 0, endFrame: 8000, gainDb: 0, fadeInFrames: 0, fadeOutFrames: 0, ...values } })
  const softer = edit({ gainDb: -6 }), both = mine => takenIn(take, edit(), mine, softer)
  // As after a save whose answer was lost.
  assert.equal(both(edit({ gainDb: -6 })), softer)
  assert.equal(both(edit({ gainDb: -3 })), undefined)
  assert.equal(both(edit({ gainDb: -6, fadeInFrames: 400 })), undefined)
  // What was undone when a save began to wait, and is redone since, stays.
  const faded = edit({ gainDb: -6, fadeInFrames: 400 })
  assert.equal(takenIn(take, softer, softer, faded, { ...edit({ startFrame: 500 }), base: edit() }), faded)
  // What was undone is no edit, and stays undone while the save changes something else.
  const undone = (file, before, saved) => takenIn(take, file, { ...before, base: before }, saved)
  assert.deepEqual(undone(softer, edit(), edit({ gainDb: -6, fadeInFrames: 400 })).audioEdit, edit({ fadeInFrames: 400 }).audioEdit)
  // The end that it had before lies ahead of the new start, and the fade is longer than the new range.
  // The volume fits every range.
  const later = edit({ startFrame: 2000 }), shorter = edit({ endFrame: 2000, gainDb: 3 })
  assert.deepEqual(undone(edit(), edit({ endFrame: 1000 }), later), later)
  assert.deepEqual(undone(edit({ gainDb: 3 }), edit({ fadeInFrames: 3000 }), shorter).audioEdit, edit({ endFrame: 2000 }).audioEdit)
})
