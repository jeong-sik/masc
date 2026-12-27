import { children, gpPlace, gpTree, one, property, textOf, words } from './gp-tree.mjs'

const invalid = () => { throw new Error('GP 파일의 표기와 원래 악보를 대조할 수 없습니다.') }
const fractional = event => !Number.isInteger(event.value)
const tied = beat => beat.notes.some(note => note.isTieOrigin || note.isTieDestination)

// A keyboard staff always needs its input address. Its GPIF only needs
// editing when the exporter can lose a tempo or a string across a tie.
export function needsNotationEdit(score, rows) {
  return score.masterBars.some(bar => bar.tempoAutomations.some(fractional)) ||
    rows.some(([track, staff]) => score.tracks[track].staves[staff].bars
      .some(bar => bar.voices.some(voice => voice.beats.some(tied))))
}

// The GP7 writer stores integer BPM, although the GPIF reader and the Studio
// tempo editor use decimals. Match automation points by their written address.
function writeTempos(tree, score) {
  const track = one(tree.root, 'MasterTrack')
  const rows = children(one(track, 'Automations'), 'Automation')
  const points = score.masterBars.map(bar => new Map(bar.tempoAutomations
    .filter(fractional)
    .map(event => [event.ratioPosition, event.value])))
  for (const row of rows) {
    if (textOf(row, 'Type') !== 'Tempo') continue
    const bar = textOf(row, 'Bar'), at = textOf(row, 'Position')
    if (!bar || !at) invalid()
    const pending = points[Number(bar)]
    const position = Number(at)
    if (!pending?.has(position)) continue
    const value = one(row, 'Value')
    const unit = words(value?.textContent ?? '')[1]
    if (unit !== '2') invalid()
    value.textContent = pending.get(position) + ' ' + unit
    pending.delete(position)
  }
  if (points.some(row => row.size)) invalid()
}

// GP follows a tie by string within a voice. The exporter can assign a new
// attack the same string as a carried note. Reserve all continuations before
// placing fresh attacks. Only pitch-entered staves use these storage slots.
export function keepTies(tree, score, rows) {
  for (const [track, staff] of rows) {
    const part = tree.row('Tracks', tree.order[track])
    const row = children(one(part, 'Staves'), 'Staff')[staff]
    const tuning = words(textOf(property(row, 'Tuning'), 'Pitches')).map(Number)
    const carried = new Map()
    for (const bar of score.tracks[track].staves[staff].bars) for (const voice of bar.voices) {
      for (const beat of voice.beats) {
        if (!tied(beat)) continue
        const address = { track, staff, bar: bar.index, voice: voice.index, beat: beat.index }
        const available = new Set(tuning.keys())
        const pending = []
        function place(note, head, from, to) {
          if (!available.delete(to)) invalid()
          if (to !== from) {
            const fret = one(property(head, 'Fret'), 'Fret')
            if (!fret?.textContent) invalid()
            const next = Number(fret.textContent) + tuning[from] - tuning[to]
            if (!Number.isInteger(next)) invalid()
            one(property(head, 'String'), 'String').textContent = String(to)
            fret.textContent = String(next)
          }
          if (note.isTieOrigin) carried.set(note, to)
        }
        for (const note of beat.notes) {
          const { head } = gpPlace(tree, score, { ...address, note: note.index })
          const raw = textOf(property(head, 'String'), 'String')
          const from = Number(raw)
          if (!raw || !Number.isInteger(tuning[from])) invalid()
          if (note.isTieDestination) place(note, head, from, carried.get(note.tieOrigin))
          else pending.push({ note, head, from })
        }
        for (const { note, head, from } of pending) {
          const to = available.has(from) ? from : available.values().next().value
          if (to === undefined) throw new Error('붙임줄과 새 음을 GP에 함께 저장할 수 없습니다. 성부를 나눠 주세요.')
          place(note, head, from, to)
        }
      }
    }
  }
}

// Only process XML just emitted by the exporter, never a user archive.
export function writeNotation(bytes, score, rows, { DOMParser, XMLSerializer }) {
  const xml = new TextDecoder('utf-8', { fatal: true }).decode(bytes)
  const tree = gpTree(new DOMParser().parseFromString(xml, 'application/xml'))
  writeTempos(tree, score)
  keepTies(tree, score, rows)
  return new TextEncoder().encode(new XMLSerializer().serializeToString(tree.doc))
}
