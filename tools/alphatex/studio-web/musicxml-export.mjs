import { musicXmlEntry, writeMusicXml, packMusicXml } from './musicxml.mjs'
import { drumKey, quarterLength } from './musicxml-note.mjs'
import { sourceHeadings, xmlText } from './musicxml-header.mjs'
import { barName, measureRepeats } from './musicxml-repeat.mjs'

function attacks(bar, includeRests) {
  const list = []
  for (const voice of bar.voices) {
    for (const beat of voice.beats) {
      if (!beat.notes.length && (!includeRests || beat.isEmpty)) continue
      const where = { start: beat.displayStart, voice: voice.index, length: quarterLength(beat) }
      if (!beat.notes.length) list.push({ ...where, pitch: null, string: null })
      for (const note of beat.notes) list.push({
        ...where,
        pitch: note.isPercussion ? drumKey(note) : note.realValueWithoutHarmonic,
        string: note.isStringed ? note.string : null,
        fret: note.isStringed ? note.fret : null,
        from: note.isTieDestination, to: note.isTieOrigin,
      })
    }
  }
  return list.sort((a, b) => a.start - b.start || a.voice - b.voice || a.pitch - b.pitch || a.string - b.string)
}

function sameAttack(a, b) {
  return a.start === b.start && a.voice === b.voice && a.pitch === b.pitch &&
    a.length[0] === b.length[0] && a.length[1] === b.length[1] &&
    a.string === b.string && a.fret === b.fret && a.from === b.from && a.to === b.to
}

// AlphaTex shares the attack checks. Only MusicXML promises these part settings.
function compareParts(expected, actual) {
  for (const track of expected.tracks) for (const staff of track.staves) {
    const copy = actual.tracks[track.index].staves[staff.index]
    const where = (track.index + 1) + '번 트랙 ' + (staff.index + 1) + '번 보표'
    if (copy.isPercussion !== staff.isPercussion ||
        !staff.isPercussion && copy.displayTranspositionPitch !== staff.displayTranspositionPitch)
      throw new Error(where + '의 악기나 기보 이조가 달라졌습니다.')
    if (staff.isStringed && !staff.isPercussion && (copy.capo !== staff.capo ||
        copy.tuning.length !== staff.tuning.length || staff.tuning.some((pitch, i) =>
          pitch - staff.transpositionPitch !== copy.tuning[i] - copy.transpositionPitch)))
      throw new Error(where + '의 조율이나 카포가 달라졌습니다.')
    for (const bar of staff.bars) {
      const read = copy.bars[bar.index]
      if (!read || read.keySignature !== bar.keySignature || read.keySignatureType !== bar.keySignatureType ||
          read.clefOttava !== bar.clefOttava || !staff.isStringed && !staff.isPercussion && read.clef !== bar.clef)
        throw new Error(where + ' ' + (bar.index + 1) + '마디의 조표나 음자리표가 달라졌습니다.')
    }
  }
}

function sameMusic(source, after, includeRests) {
  // An empty GP bar has no written beat. MusicXML supplies a full-bar
  // rest for it so the following staff starts on the same downbeat.
  if (includeRests && source.isEmpty) {
    const voices = after.voices.filter(v => !v.isEmpty)
    const rest = voices[0]?.beats[0]
    return voices.length === 1 && voices[0].index === 0 && rest?.isFullBarRest &&
      rest.displayDuration === after.masterBar.calculateDuration()
  }
  const written = attacks(source, includeRests), reread = attacks(after, includeRests)
  return written.length === reread.length && written.every((attack, i) => sameAttack(attack, reread[i]))
}

export function compareWrittenScore(expected, actual, expanded) {
  if (expected.tracks.length !== actual.tracks.length || expected.masterBars.length !== actual.masterBars.length)
    throw new Error('다시 읽은 악보의 파트 또는 마디 수가 달라졌습니다.')
  for (const master of expected.masterBars) {
    const after = actual.masterBars[master.index]
    if (master.timeSignatureNumerator !== after.timeSignatureNumerator ||
      master.timeSignatureDenominator !== after.timeSignatureDenominator ||
      master.isRepeatStart !== after.isRepeatStart || master.repeatCount !== after.repeatCount ||
      master.alternateEndings !== after.alternateEndings)
      throw new Error((master.index + 1) + '마디의 박자나 반복 정보가 달라졌습니다. GP 사본을 사용하세요.')
  }
  for (const track of expected.tracks) {
    const copy = actual.tracks[track.index]
    if (track.staves.length !== copy.staves.length) throw new Error(track.name + '의 보표 수가 달라졌습니다.')
    for (const staff of track.staves) {
      const other = copy.staves[staff.index]
      for (const bar of staff.bars) {
        const repeat = expanded?.get(bar), source = repeat?.source ?? bar
        const after = other.bars[bar.index]
        if (!after || source.simileMark !== after.simileMark)
          throw new Error(barName(staff, bar.index) + '의 앞 마디 반복 기호가 달라졌습니다. GP 사본을 사용하세요.')
        // A reader that honours the symbol plays the original bar, which
        // we check in its own position. Verify the repeated notes and rests
        // at the destination as well when reading without the symbols.
        if (source.simileMark) continue
        if (!sameMusic(source, after, Boolean(repeat)))
          throw new Error(barName(staff, bar.index) + '의 음표·길이·운지가 달라졌습니다. GP 사본을 사용하세요.')
      }
    }
  }
}

function literalMusic(xml) {
  const doc = new DOMParser().parseFromString(xmlText(xml), 'application/xml')
  for (const mark of Array.from(doc.getElementsByTagName('measure-repeat'))) mark.parentElement.remove()
  return new TextEncoder().encode(new XMLSerializer().serializeToString(doc))
}

export function exportMusicXml(score, { engine, zip, compressed }) {
  const repeats = measureRepeats(score, engine.model)
  const xml = writeMusicXml(score, engine.model, repeats)
  const bytes = compressed ? packMusicXml(xml, zip) : xml
  const read = data => engine.importer.ScoreLoader.loadScoreFromBytes(data, new engine.Settings())
  const result = read(bytes)
  const files = compressed ? zip.unzipSync(bytes) : null
  sourceHeadings(result, bytes, files)
  if (score.title && result.title !== score.title)
    throw new Error('다시 읽은 MusicXML의 제목이 달라졌습니다.')
  compareWrittenScore(score, result)
  compareParts(score, result)
  if (repeats.size) compareWrittenScore(score, read(literalMusic(files ? files[musicXmlEntry] : bytes)), repeats)
  return bytes
}
