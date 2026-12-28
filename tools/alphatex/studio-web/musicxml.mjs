import { tag, escapeXml, spelling, drumKey, partDivisions, writeBeat } from './musicxml-note.mjs'
import { barName, measureRepeats, repeatStyle } from './musicxml-repeat.mjs'
import { instrumentInterval } from './harmony.mjs'

function partInfo({ track, part, repeats }) {
  const info = track.playbackInfo, drums = new Set()
  for (const staff of track.staves) if (staff.isPercussion) {
    for (const bar of staff.bars) {
      if (repeats.has(bar)) continue
      for (const voice of bar.voices) for (const beat of voice.beats)
        for (const note of beat.notes) drums.add(drumKey(note))
    }
  }
  const ids = drums.size ? [...drums].map(key => ({ id: part + '-D' + key, key })) : [{ id: part + '-I1' }]
  const name = track.name || 'Track ' + (track.index + 1)
  let xml = tag('part-name', name) + tag('part-abbreviation', track.shortName)
  for (const { id, key } of ids) xml += '<score-instrument id="' + id + '">' +
    tag('instrument-name', key === undefined ? name : name + ' ' + key) + '</score-instrument>'
  for (const { id, key } of ids) {
    xml += '<midi-instrument id="' + id + '">' + tag('midi-channel', key === undefined ? info.primaryChannel % 16 + 1 : 10) +
      tag('midi-program', info.program + 1) + (key === undefined ? '' : tag('midi-unpitched', key + 1)) +
      tag('volume', info.volume / 16 * 100) + tag('pan', (info.balance - 8) / 8 * 90) + '</midi-instrument>'
  }
  return '<score-part id="' + part + '">' + xml + '</score-part>'
}

const numbered = (staff, multi) => multi ? ' number="' + (staff.index + 1) + '"' : ''
function keySignature(staff, index, { model, multi }) {
  const bar = staff.bars[index], prior = staff.bars[index - 1]
  if (prior && bar.keySignature === prior.keySignature && bar.keySignatureType === prior.keySignatureType) return ''
  return '<key' + numbered(staff, multi) + '>' + tag('fifths', bar.keySignature) +
    tag('mode', bar.keySignatureType === model.KeySignatureType.Minor ? 'minor' : 'major') + '</key>'
}

function transpose(staff, multi) {
  if (staff.isPercussion || staff.displayTranspositionPitch === 0) return ''
  const { diatonic, chromatic, octaves } = instrumentInterval(staff.displayTranspositionPitch)
  return '<transpose' + numbered(staff, multi) + '>' + tag('diatonic', diatonic) + tag('chromatic', chromatic) +
    (octaves ? tag('octave-change', octaves) : '') + '</transpose>'
}

function clef(staff, index, { model, multi }) {
  const bar = staff.bars[index], prior = staff.bars[index - 1]
  if (prior && bar.clef === prior.clef && bar.clefOttava === prior.clefOttava) return ''
  const sign = staff.isPercussion ? 'percussion' : staff.isStringed ? 'TAB' : model.Clef[bar.clef]
  let text
  if (sign === 'percussion' || sign === 'TAB') text = tag('sign', sign)
  else if (['C3', 'C4', 'F4', 'G2'].includes(sign)) text = tag('sign', sign[0]) + tag('line', sign[1])
  else throw new Error('음자리표를 MusicXML로 옮길 수 없습니다. ' + (index + 1) + '마디')
  const change = model.Ottavia.Regular - bar.clefOttava
  if (change) text += tag('clef-octave-change', change)
  return '<clef' + numbered(staff, multi) + '>' + text + '</clef>'
}
function staffInfo(staff, multi) {
  if (!staff.isStringed || staff.isPercussion) return ''
  const tunings = [...staff.tuning].reverse().map((value, index) =>
    '<staff-tuning line="' + (index + 1) + '">' + spelling(value - staff.transpositionPitch, 0, 'tuning-') + '</staff-tuning>')
  return '<staff-details' + numbered(staff, multi) + '>' + tag('staff-lines', tunings.length) +
    tunings.join('') + (staff.capo ? tag('capo', staff.capo) : '') + '</staff-details>'
}
function attributes(master, context) {
  const { track, multi, divisions } = context
  const index = master.index, first = index === 0
  const prev = track.score.masterBars[index - 1]
  let body = first ? tag('divisions', divisions) : ''
  for (const staff of track.staves) body += keySignature(staff, index, context)
  if (!prev || prev.timeSignatureDenominator !== master.timeSignatureDenominator ||
    prev.timeSignatureNumerator !== master.timeSignatureNumerator || prev.isFreeTime !== master.isFreeTime)
    body += master.isFreeTime ? '<time><senza-misura/></time>' :
      '<time>' + tag('beats', master.timeSignatureNumerator) + tag('beat-type', master.timeSignatureDenominator) + '</time>'
  if (first && multi) body += tag('staves', track.staves.length)
  for (const staff of track.staves) body += clef(staff, index, context)
  if (first) {
    for (const staff of track.staves) body += staffInfo(staff, multi)
    for (const staff of track.staves) body += transpose(staff, multi)
  }
  for (const staff of track.staves) body += repeatStyle(staff, index, context.repeats)
  return body ? '<attributes>' + body + '</attributes>' : ''
}

function boundary(master, bars, left) {
  let body = ''
  const end = !left && master.isRepeatEnd
  if (end) body += '<bar-style>light-heavy</bar-style>'
  else if (!left && master.isDoubleBar) body += '<bar-style>light-light</bar-style>'
  const mask = master.alternateEndings
  if (mask && bars[master.index + (left ? -1 : 1)]?.alternateEndings !== mask) {
    const numbers = Array.from({ length: 8 }, (_, i) => i + 1).filter(n => mask & (1 << (n - 1)))
    const kind = left ? 'start' : end ? 'stop' : 'discontinue'
    body += '<ending number="' + numbers.join(',') + '" type="' + kind + '"/>'
  }
  if (left && master.isRepeatStart) body += '<repeat direction="forward"/>'
  if (end) body += '<repeat direction="backward" times="' + master.repeatCount + '"/>'
  return body ? '<barline location="' + (left ? 'left' : 'right') + '">' + body + '</barline>' : ''
}

const direction = (symbol, after = '') => '<direction><direction-type>' + symbol + '</direction-type>' + after + '</direction>'
function directions(master, divisions) {
  let xml = ''
  const section = master.section
  if (section?.marker) xml += direction(tag('rehearsal', section.marker))
  if (section?.text) xml += direction(tag('words', section.text))
  const length = master.timeSignatureNumerator * 4 * divisions / master.timeSignatureDenominator
  for (const tempo of master.tempoAutomations) {
    const offset = tempo.ratioPosition * length
    xml += direction('<metronome><beat-unit>quarter</beat-unit>' + tag('per-minute', tempo.value) + '</metronome>',
      (offset ? tag('offset', offset) : '') + '<sound tempo="' + tempo.value + '"/>')
  }
  return xml
}

function measure(master, context) {
  const { model, track, divisions, multi } = context
  const bars = track.score.masterBars
  const opening = '<measure number="' + (master.index + 1) + '"' + (master.isAnacrusis ? ' implicit="yes"' : '') + '>'
  let xml = opening + boundary(master, bars, true) + attributes(master, context)
  if (track.index === 0) xml += directions(master, divisions)
  let elapsed = 0
  const capacity = master.timeSignatureNumerator * 4 * divisions / master.timeSignatureDenominator
  for (const staff of track.staves) {
    const bar = staff.bars[master.index], repeat = context.repeats.get(bar)
    const voices = (repeat?.source ?? bar).voices.filter(voice => !voice.isEmpty && voice.beats.length)
    for (const voice of voices.length ? voices : [null]) {
      if (elapsed) xml += '<backup>' + tag('duration', elapsed) + '</backup>'
      elapsed = 0
      const destination = multi ? tag('staff', staff.index + 1) : ''
      if (!voice) {
        elapsed = capacity
        xml += '<note><rest measure="yes"/>' + tag('duration', elapsed) + tag('voice', 1) + destination + '</note>'
        continue
      }
      let dynamic
      for (const beat of voice.beats) {
        if (beat.text) xml += direction(tag('words', beat.text), destination)
        if (beat.dynamics !== dynamic && beat.notes.length) {
          dynamic = beat.dynamics
          const sign = model.DynamicValue[dynamic]?.toLowerCase()
          if (sign) xml += direction('<dynamics><' + sign + '/></dynamics>', destination)
        }
        const pulse = writeBeat(beat, context)
        xml += pulse.xml
        elapsed += pulse.duration
      }
      if (repeat && !master.isFreeTime && elapsed > capacity)
        throw new Error(barName(staff, master.index) + '에서 반복할 음표의 길이가 마디를 넘습니다.')
    }
  }
  return xml + boundary(master, bars, false) + '</measure>'
}

export function writeMusicXml(score, model, repeats = measureRepeats(score, model)) {
  const contexts = score.tracks.map((track, index) => ({
    track, part: 'P' + (index + 1), model, repeats, multi: track.staves.length > 1, divisions: partDivisions(track, repeats),
  }))
  const creator = (role, text) => text ? '<creator type="' + role + '">' + escapeXml(text) + '</creator>' : ''
  const header = '<?xml version="1.0" encoding="UTF-8"?><score-partwise version="4.0">' +
    (score.title ? '<work>' + tag('work-title', score.title) + '</work>' : '') +
    tag('movement-title', score.subTitle) + '<identification>' +
    creator('composer', score.music) + creator('lyricist', score.words) + creator('artist', score.artist) +
    tag('rights', score.copyright) + '<encoding><software>MASC Music Studio</software></encoding></identification>' +
    '<part-list>' + contexts.map(partInfo).join('') + '</part-list>'
  const parts = contexts.map(c => '<part id="' + c.part + '">' +
    score.masterBars.map(bar => measure(bar, c)).join('') + '</part>')
  return new TextEncoder().encode(header + parts.join('') + '</score-partwise>')
}

export const musicXmlEntry = 'score.musicxml'

export function packMusicXml(xml, zip) {
  const container = '<?xml version="1.0" encoding="UTF-8"?><container><rootfiles>' +
    '<rootfile full-path="' + musicXmlEntry + '" media-type="application/vnd.recordare.musicxml+xml"/></rootfiles></container>'
  return zip.zipSync({
    mimetype: [zip.strToU8('application/vnd.recordare.musicxml'), { level: 0 }],
    'META-INF/container.xml': zip.strToU8(container),
    [musicXmlEntry]: xml,
  })
}
