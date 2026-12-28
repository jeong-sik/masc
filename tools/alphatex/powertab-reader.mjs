import { PowerTabStream } from './powertab-stream.mjs'
import { chordName, stringsIn, system } from './powertab-notation.mjs'

const signature = 0x62617470 // ptab, little endian
const version17 = 4, songType = 0, lessonType = 1
const release = { audio: 0, video: 1, bootleg: 2, none: 3 }
const fontCount = 3, fontMetrics = 15, rectangleSize = 16
const instrumentBits = 8, midiMax = 127, lastSystem = 0xffff
const midi = (r, field) => r.range(r.byte(), 0, midiMax, field)

function recording(r) {
  const kind = r.byte()
  const live = () => !!r.range(r.byte(), 0, 1, '실황 표시')
  switch (kind) {
    case release.audio:
      return { kind: 'audio', type: r.range(r.byte(), 0, 5, '음반 종류'), title: r.text(), year: r.word(), live: live() }
    case release.video:
      return { kind: 'video', title: r.text(), live: live() }
    case release.bootleg:
      return { kind: 'bootleg', title: r.text(), month: r.word(), day: r.word(), year: r.word() }
    case release.none: return null
    default: return r.fail('발매 방식이 잘못되었습니다.')
  }
}

function header(r) {
  if (r.long() !== signature) r.fail('파일 시작 표식이 다릅니다. .ptb 악보를 선택하세요.')
  if (r.word() !== version17) r.fail('1.7 버전의 .ptb 악보만 읽을 수 있습니다.')
  const kind = r.byte()
  if (kind === lessonType) {
    const title = r.text(), subtitle = r.text()
    const style = r.range(r.word(), 0, 18, '레슨 장르'), level = r.range(r.byte(), 0, 2, '난이도')
    r.warnings.add('레슨의 장르와 난이도는 GP 사본에 옮기지 않습니다.')
    return { kind: 'lesson', title, subtitle, style, level, artist: '', author: r.text(),
      notes: r.text(), copyright: r.text() }
  }
  if (kind !== songType) r.fail('곡과 레슨 중 어떤 문서인지 알 수 없습니다.')
  const content = r.range(r.byte(), 0, 7, '곡 구성')
  if (content & 4) r.warnings.add('타악기 구성 표시는 원본에만 남습니다.')
  const title = r.text(), artist = r.text(), source = recording(r)
  if (source) r.warnings.add('발매 정보는 원본에만 남습니다.')
  const traditional = !!r.range(r.byte(), 0, 1, '작곡자 구분')
  const composer = traditional ? '' : r.text(), lyricist = traditional ? '' : r.text()
  const arranger = r.text(), guitarTranscriber = r.text(), bassTranscriber = r.text()
  const copyright = r.text(), lyrics = r.text(), guitarNotes = r.text(), bassNotes = r.text()
  return { kind: 'song', title, subtitle: '', artist, source, traditional, author: composer, composer,
    lyricist, arranger, guitarTranscriber, bassTranscriber, copyright, lyrics, guitarNotes, bassNotes,
    notes: guitarNotes || bassNotes }
}

function font(r) {
  r.text()
  // Point size and weight (32 bits each), three style bytes and COLORREF.
  r.skip(fontMetrics)
}

function guitar(r) {
  const number = r.range(r.byte(), 0, instrumentBits - 1, '악기 번호'), name = r.text()
  const program = midi(r, 'MIDI 음색'), volume = midi(r, '음량'), pan = midi(r, '좌우 위치')
  const effects = { reverb: midi(r, '잔향'), chorus: midi(r, '코러스'),
    tremolo: midi(r, '트레몰로'), phaser: midi(r, '페이저') }
  if (Object.values(effects).some(Boolean)) r.warnings.add('악기별 음향 효과는 GP 사본에 옮기지 않습니다.')
  const capo = r.range(r.byte(), 0, 12, '카포'), tuningName = r.text(), flags = r.byte()
  // The sign is separate from the six-bit magnitude. The display offset
  // does not change the sound of an open string.
  const notationOffset = r.range((flags >>> 1) & 63, 0, 12, '표시 이조') * (flags & 128 ? -1 : 1)
  const count = stringsIn(r, r.byte())
  const tuning = Array.from({ length: count }, () => midi(r, '개방현 음높이'))
  return { number, name, program, volume, pan, effects, capo, tuningName, tuning, notationOffset }
}

function guitarIn(r) {
  const system = r.word(), staff = r.byte(), position = r.byte()
  // The low byte addresses rhythm slashes, which have a separate part.
  const slashes = r.byte(), mask = r.byte()
  if (slashes) r.warnings.add('리듬 슬래시용 악기 배정은 원본에만 남습니다.')
  return { system, staff, position, mask }
}

function tempo(r) {
  const system = r.word(), position = r.byte(), data = r.long(), description = r.text()
  const kind = (data >>> 27) & 3
  if (kind !== 1 || data >>> 29) r.fail('기준 음가 전환이나 점진적인 빠르기 변화는 지원하지 않습니다.')
  const unit = r.range((data >>> 23) & 15, 0, 9, '빠르기 기준 음가')
  const beats = r.range(data & 0xffff, 40, 300, '분당 박 수')
  const feel = r.range((data >>> 16) & 7, 0, 4, '스윙 종류')
  if (feel) r.warnings.add('빠르기 표식의 스윙 설정은 원본에만 남습니다.')
  // Units alternate between plain and dotted, starting at a half note.
  const bpm = beats * (unit & 1 ? 3 : 2) / 2 ** (unit >>> 1)
  return { system, position, bpm, beats, unit, feel, description }
}

function score(r, kind) {
  const guitars = r.list('CGuitar', guitar, instrumentBits)
  if (new Set(guitars.map(g => g.number)).size !== guitars.length) r.fail('악기 번호가 중복됩니다.')
  r.list('CChordDiagram', () => {
    chordName(r)
    r.range(r.byte(), 0, 20, '도표의 첫 프렛')
    r.skip(stringsIn(r, r.byte()))
  })
  r.list('CFloatingText', () => {
    r.text()
    r.skip(rectangleSize + 1) // rectangle and alignment
    font(r)
    r.warnings.add('악보 위의 독립된 글상자는 원본에만 남습니다.')
  })
  const guitarIns = r.list('CGuitarIn', guitarIn)
  const tempos = r.list('CTempoMarker', tempo)
  const dynamics = r.list('CDynamic', () => ({
    system: r.word(), staff: r.byte(), position: r.byte(), levels: r.word(),
  }))
  if (dynamics.length) r.warnings.add('셈여림 변화는 생략하고 각 악기의 시작 음량으로 옮깁니다.')
  if (r.count()) r.fail('반복 괄호가 있는 악보는 지원하지 않습니다.')
  const systems = r.list('CSection', system, lastSystem + 1)
  const mask = guitars.reduce((set, guitar) => set | (1 << guitar.number), 0)
  for (const event of guitarIns) {
    if (!systems[event.system]?.staves[event.staff]) r.fail('악기 배정에 해당하는 보표가 없습니다.')
    if (event.mask & ~mask) r.fail('보표에 없는 악기가 배정되었습니다.')
  }
  for (const marker of tempos) if (!systems[marker.system]) r.fail('빠르기 표식에 해당하는 단이 없습니다.')
  for (const marker of dynamics)
    if (!systems[marker.system]?.staves[marker.staff]) r.fail('셈여림 표식에 해당하는 보표가 없습니다.')
  return { kind, guitars, systems, tempos, guitarIns, dynamics }
}

export function readPowerTab(bytes) {
  const r = new PowerTabStream(bytes)
  const info = header(r)
  const scores = [score(r, 'guitar'), score(r, 'bass')]
  for (let i = 0; i < fontCount; i++) font(r)
  r.finish()
  return { ...info, scores, warnings: [...r.warnings] }
}
