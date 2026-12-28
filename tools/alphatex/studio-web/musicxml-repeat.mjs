export function barName(staff, index) {
  const part = staff.track.name || (staff.track.index + 1) + '번 트랙'
  return part + ' ' + (staff.index + 1) + '번 보표 ' + (index + 1) + '마디'
}

// Resolve an entire chain in written order. Every reference is local to
// one staff, so a repeat on the left hand never replaces the right hand.
export function measureRepeats(score, { SimileMark }) {
  const repeats = new Map()
  const { None, Simple, FirstOfDouble, SecondOfDouble } = SimileMark
  for (const track of score.tracks) for (const staff of track.staves) {
    if (staff.bars.length !== score.masterBars.length)
      throw new Error(track.name + '의 보표와 전체 악보의 마디 수가 다릅니다.')
    for (let i = 0; i < staff.bars.length; i++) {
      const bar = staff.bars[i]
      if (!bar || bar.index !== i) throw new Error(barName(staff, i) + '를 찾을 수 없습니다.')
      const mark = bar.simileMark
      if (mark === None) continue
      const where = barName(staff, i)
      if (mark !== Simple && mark !== FirstOfDouble && mark !== SecondOfDouble)
        throw new Error(where + '의 반복 기호를 읽지 못했습니다.')
      if (mark === FirstOfDouble && staff.bars[i + 1]?.simileMark !== SecondOfDouble ||
          mark === SecondOfDouble && staff.bars[i - 1]?.simileMark !== FirstOfDouble)
        throw new Error(where + '에서 두 마디 반복 기호의 짝을 찾지 못했습니다.')
      const size = mark === Simple ? 1 : 2
      const prior = staff.bars[i - size]
      if (!prior) throw new Error(where + '에서 반복할 원래 마디를 찾지 못했습니다.')
      const source = repeats.get(prior)?.source ?? prior
      const length = source.masterBar.calculateDuration()
      if (!(length > 0) || length !== bar.masterBar.calculateDuration())
        throw new Error(where + '와 반복할 원래 마디(' + (source.index + 1) + '마디)의 길이가 다릅니다.')
      repeats.set(bar, { source, size, start: mark !== SecondOfDouble, end: mark !== FirstOfDouble })
    }
  }
  return repeats
}

// MusicXML styles end in the first measure after a pattern. Close the
// previous one before starting a new one on the same downbeat. There is
// no extra measure or closing sign at the end of a part.
export function repeatStyle(staff, index, repeats) {
  const current = repeats.get(staff.bars[index])
  const stop = repeats.get(staff.bars[index - 1])?.end
  if (!stop && !current?.start) return ''
  const style = mark => '<measure-style number="' + (staff.index + 1) + '">' + mark + '</measure-style>'
  let xml = stop ? style('<measure-repeat type="stop"/>') : ''
  if (current?.start)
    xml += style('<measure-repeat type="start" slashes="' + current.size + '">' + current.size + '</measure-repeat>')
  return xml
}
