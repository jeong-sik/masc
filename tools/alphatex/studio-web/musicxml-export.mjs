import { writeMusicXml, packMusicXml } from './musicxml.mjs'
import { drumKey, quarterLength } from './musicxml-note.mjs'
import { sourceHeadings } from './musicxml-header.mjs'

function attacks(bar) {
  const list = []
  for (const voice of bar.voices) {
    for (const beat of voice.beats) for (const note of beat.notes) {
      list.push({
        start: beat.displayStart, voice: voice.index, length: quarterLength(beat),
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

export function compareWrittenScore(expected, actual) {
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
        const written = attacks(bar)
        const reread = other.bars[bar.index] ? attacks(other.bars[bar.index]) : []
        if (written.length !== reread.length || written.some((attack, i) => !sameAttack(attack, reread[i])))
          throw new Error(track.name + ' ' + (bar.index + 1) + '마디의 음표·길이·운지가 달라졌습니다. GP 사본을 사용하세요.')
      }
    }
  }
}

export function exportMusicXml(score, { engine, zip, compressed }) {
  const xml = writeMusicXml(score, engine.model)
  const bytes = compressed ? packMusicXml(xml, zip) : xml
  const result = engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
  sourceHeadings(result, bytes, compressed ? zip.unzipSync(bytes) : null)
  if (score.title && result.title !== score.title)
    throw new Error('다시 읽은 MusicXML의 제목이 달라졌습니다.')
  compareWrittenScore(score, result)
  return bytes
}
