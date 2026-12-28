// The system stores the last barline as one byte, but stores the first
// and every interior barline with a key, meter and rehearsal sign.
const rectangleSize = 16, spacingFields = 4, chordNameSize = 6
const columns = 256, minStrings = 3, maxStrings = 7, maxFret = 29
const barType = { plain: 0, double: 1, free: 2, start: 3, end: 4, final: 5 }
const commonTime = 0x400000, cutTime = 0x800000, noLetter = 0x7f
const noteFlag = {
  tie: 0x01, dead: 0x02, tieWrap: 0x04, hammer: 0x08, pullOff: 0x10,
  openEnd: 0x20, harmonic: 0x40, ghost: 0x80, octave: 0xf00,
}
const attack = {
  rest: 0x04, staccato: 0x200, palmMute: 0x2000, grace: 0x18000, letRing: 0x80000,
  feel: 0x60000, otherMarks: 0x105df8,
}
const groupNames = new Map([[1, 'start'], [2, 'middle'], [4, 'end']])
const durations = new Set([1, 2, 4, 8, 16, 32, 64])

export function stringsIn(r, count) {
  return r.range(count, minStrings, maxStrings, '현 개수')
}

export function chordName(r) {
  r.skip(chordNameSize)
  r.warnings.add('코드 이름과 코드 도표는 GP 사본에 옮기지 않습니다.')
}

function line(r, packed) {
  const type = r.range(packed >>> 5, barType.plain, barType.final, '마디선 종류')
  if (type === barType.free) r.fail('자유 박자 마디선은 지원하지 않습니다.')
  if (type === barType.double || type === barType.final)
    r.warnings.add('겹세로줄과 끝세로줄의 모양은 달라질 수 있습니다.')
  return { start: type === barType.start, count: type === barType.end
    ? r.range(packed & 31, 2, 24, '도돌이표 횟수') : 0 }
}

function boundary(r) {
  const position = r.byte(), mark = line(r, r.byte())
  const key = r.byte()
  // A cancellation carries the old accidentals for drawing naturals.
  const steps = key & 0x20 ? 0 : r.range(key & 15, 0, 14, '조표')
  const keySignature = steps > 7 ? 7 - steps : steps
  const meter = r.long()
  const common = !!(meter & commonTime), cut = !!(meter & cutTime)
  if (common && cut) r.fail('두 박자 기호가 겹칩니다.')
  const numerator = common ? 4 : cut ? 2 : (meter >>> 27) + 1
  const denominator = common ? 4 : cut ? 2 : 2 ** ((meter >>> 24) & 7)
  r.range(denominator, 2, 32, '박자표 분모')
  r.range(r.byte(), 0, 32, '박자표의 펄스 수')
  const index = r.byte(), description = r.text()
  const letter = index === noLetter ? '' : String.fromCharCode(r.range(index, 65, 90, '구간 기호'))
  const section = letter || description ? { letter, description } : null
  return { position, mark, numerator, denominator, keySignature, minor: !!(key & 0x40), section }
}

// Complex symbols have a one-byte kind in the most significant byte.
// Their remaining three bytes have a separate layout for each kind.
function effects(r, limit, read) {
  const count = r.range(r.byte(), 0, limit, '주법 기호 개수')
  if (!count) return
  const seen = new Set()
  for (let i = 0; i < count; i++) {
    const word = r.long(), kind = String.fromCharCode(word >>> 24)
    if (seen.has(kind)) r.fail('같은 주법 기호가 두 번 있습니다.')
    seen.add(kind)
    read(kind, word)
  }
}

function note(r, strings) {
  const packed = r.byte(), flags = r.word()
  const string = r.range(packed >>> 5, 0, strings - 1, '줄 번호')
  const fret = r.range(packed & 31, 0, maxFret, '프렛')
  if (flags & 0xf000) r.fail('알 수 없는 음표 표시가 있습니다.')
  if (flags & noteFlag.openEnd)
    r.warnings.add('연결음이 없는 해머온과 풀오프는 일반 음으로 옮깁니다.')
  if (flags & noteFlag.octave) r.warnings.add('개별 음의 옥타브 표시를 생략합니다.')
  if (flags & noteFlag.tieWrap) r.warnings.add('단 사이의 붙임줄 배치는 달라질 수 있습니다.')
  const connected = !(flags & noteFlag.openEnd)
  const hammer = connected && !!(flags & noteFlag.hammer)
  const pullOff = connected && !!(flags & noteFlag.pullOff)
  if (hammer && pullOff) r.fail('한 음에 해머온과 풀오프가 겹칩니다.')
  let slide = null, bend = null
  effects(r, 3, (kind, data) => {
    switch (kind) {
      case 'd':
        slide = { into: r.range((data >>> 16) & 255, 0, 6, '슬라이드 진입'),
          out: r.range((data >>> 8) & 255, 0, 4, '슬라이드 종료'), steps: data << 24 >> 24 }
        break
      case 'e':
        bend = { type: r.range((data >>> 20) & 15, 0, 7, '벤드 종류'),
          pitch: r.range((data >>> 4) & 15, 0, 12, '벤드 높이'), release: r.range(data & 15, 0, 12, '벤드 해제 높이'),
          duration: r.range((data >>> 8) & 255, 0, 9, '벤드 길이'),
          start: r.range((data >>> 18) & 3, 0, 2, '벤드 시작점'), end: r.range((data >>> 16) & 3, 0, 2, '벤드 끝점') }
        break
      case 'f':
      case 'h': return r.fail('탭 하모닉스와 인공 하모닉스는 지원하지 않습니다.')
      case 'g': r.warnings.add('트릴은 원래 음 하나로 옮깁니다.'); break
      default: r.fail('알 수 없는 음표 주법이 있습니다.')
    }
  })
  return { string, fret, tie: !!(flags & noteFlag.tie), dead: !!(flags & noteFlag.dead), hammer, pullOff,
    harmonic: !!(flags & noteFlag.harmonic), ghost: !!(flags & noteFlag.ghost), slide, bend }
}

function voice(r, strings) {
  let previous = -1, open = null
  const beats = r.list('CPosition', () => {
    const position = r.byte(), beaming = r.word(), data = r.long()
    if (position <= previous) r.fail('성부 안의 박이 겹치거나 순서가 바뀌었습니다.')
    previous = position
    const duration = data >>> 24, dots = data & 3, rest = !!(data & attack.rest)
    if (!durations.has(duration) || dots === 3) r.fail('음가와 점을 확인하세요.')
    if (data & attack.grace) r.fail('꾸밈음의 길이를 정확히 옮길 수 없습니다.')
    if (data & attack.feel) r.warnings.add('박마다 지정한 스윙은 기보된 길이로 옮깁니다.')
    if (data & attack.otherMarks)
      r.warnings.add('비브라토·피킹·강세·아르페지오·페르마타 등 일부 박 기호를 생략합니다.')
    if (beaming & 0xff80) r.warnings.add('기둥 묶음은 새 악보의 박자에 따라 달라질 수 있습니다.')
    effects(r, 2, kind => {
      if (kind === 'j') r.fail('여러 마디를 합친 쉼표는 지원하지 않습니다.')
      if (kind !== 'a' && kind !== 'c') r.fail('알 수 없는 박 기호가 있습니다.')
      r.warnings.add('박에 붙은 음량 변화와 트레몰로 암 기호를 생략합니다.')
    })

    // Only the first position has to encode the tuplet ratio.
    const tag = (data >>> 21) & 7, group = groupNames.get(tag)
    if (!group && (tag || open)) r.fail('잇단음 묶음이 끊겼습니다.')
    if (group === 'start') {
      if (open) r.fail('잇단음 묶음이 겹칩니다.')
      open = { actual: r.range(((beaming >>> 3) & 15) + 1, 2, 16, '잇단음 수'),
        normal: r.range((beaming & 7) + 1, 2, 8, '잇단음 기준 수') }
    }
    if (group && !open) r.fail('잇단음 묶음의 시작이 없습니다.')
    const tuplet = group ? { ...open, group } : null
    if (group === 'end') open = null
    const notes = r.list('CLineData', () => note(r, strings), strings)
    if (rest !== (notes.length === 0)) r.fail('박의 쉼표 표시와 음표 개수가 맞지 않습니다.')
    if (new Set(notes.map(n => n.string)).size !== notes.length) r.fail('한 줄에 두 음이 겹칩니다.')
    return { position, duration, dots, rest, notes, tuplet,
      palmMute: !!(data & attack.palmMute), letRing: !!(data & attack.letRing), staccato: !!(data & attack.staccato) }
  }, columns)
  if (open) r.fail('잇단음 묶음의 끝이 없습니다.')
  return beats
}

function staff(r) {
  const layout = r.byte(), strings = stringsIn(r, layout & 15)
  const clef = r.range(layout >>> 4, 0, 1, '음자리표') ? 'bass' : 'treble'
  r.skip(spacingFields)
  return { strings, clef, voices: [voice(r, strings), voice(r, strings)] }
}

export function system(r) {
  r.skip(rectangleSize)
  const end = line(r, r.byte())
  r.skip(spacingFields)
  const first = boundary(r)
  if (first.mark.count || end.start) r.fail('단 경계의 도돌이표 방향을 확인하세요.')
  if (r.count()) r.fail('세뇨와 코다 등 이동 지시가 있는 단은 지원하지 않습니다.')
  r.list('CChordText', () => { r.byte(); chordName(r) })
  if (r.count()) r.fail('별도 리듬 슬래시 성부는 지원하지 않습니다.')
  const staves = r.list('CStaff', staff)
  const boundaries = [first, ...r.list('CMusicBar', boundary, columns - 1)]
  const bars = boundaries.map(({ mark, ...bar }, i) => {
    if (i && bar.position <= boundaries[i - 1].position) r.fail('마디선이 겹치거나 순서가 바뀌었습니다.')
    return { ...bar, repeatStart: mark.start, repeatCount: (boundaries[i + 1]?.mark ?? end).count }
  })
  return { bars, staves }
}
