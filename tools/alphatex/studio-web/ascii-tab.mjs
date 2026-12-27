import { integer } from './gp-tree.mjs'
import { readTab, writeTab } from './ascii-tab-text.mjs'
import { checkTuning, fullRest, meter, noteValue, tempoBpm, verifyBar } from './ascii-tab-values.mjs'
export { inspectAsciiTab } from './ascii-tab-text.mjs'

// A single TAB row represents one physical string. Both the plan and the
// text count from the top, GP counts from the bass side.
function makeScore(plan, model) {
  const score = new model.Score()
  score.title = plan.title
  let prior
  for (const measure of plan.bars) {
    const master = new model.MasterBar()
    master.timeSignatureNumerator = measure.numerator
    master.timeSignatureDenominator = measure.denominator
    if (measure.tempo !== prior)
      master.tempoAutomations.push(model.Automation.buildTempoAutomation(false, 0, measure.tempo, 2))
    prior = measure.tempo
    score.addMasterBar(master)
  }

  const track = new model.Track(), staff = new model.Staff()
  const bass = plan.program >= 32 && plan.program < 40
  score.addTrack(track)
  track.addStaff(staff)
  track.name = plan.name || (bass ? 'Bass' : 'Guitar')
  track.playbackInfo.program = plan.program
  track.playbackInfo.primaryChannel = track.playbackInfo.secondaryChannel = 0
  staff.displayTranspositionPitch = -12
  staff.showStandardNotation = staff.showTablature = true
  staff.stringTuning = new model.Tuning('', [...plan.tuning], false)
  staff.capo = plan.capo
  for (const measure of plan.bars) {
    const bar = new model.Bar(), voice = new model.Voice()
    bar.clef = bass ? model.Clef.F4 : model.Clef.G2
    staff.addBar(bar)
    bar.addVoice(voice)
    for (const { value, heads } of measure.beats) {
      const beat = new model.Beat()
      beat.duration = value.duration
      beat.dots = value.dots
      if (value.tupletNumerator !== undefined) {
        beat.tupletNumerator = value.tupletNumerator
        beat.tupletDenominator = value.tupletDenominator
      }
      voice.addBeat(beat)
      for (const head of heads) {
        const string = plan.tuning.length + 1 - head.string
        beat.addNote(Object.assign(new model.Note(), head, { string }))
      }
    }
  }
  return score
}

function attack(note, { tuning, capo }, where, warn) {
  const string = tuning.length + 1 - note.string
  if (!note.isStringed || !Number.isInteger(string) || string < 1 || string > tuning.length)
    throw new Error(where + '에 줄 번호가 없는 음이 있습니다. TAB 운지를 지정하세요.')
  const open = tuning[string - 1] + capo
  const fret = integer(note.fret, 0, 127 - open, where + ' ' + string + '번 줄 프렛')
  if (note.realValueWithoutHarmonic !== open + fret)
    throw new Error(where + '의 이조된 음높이를 같은 조율과 프렛으로 쓸 수 없습니다.')
  if (note.isTieDestination && (note.tieOrigin?.beat !== note.beat.previousBeat || note.tieOrigin?.string !== note.string))
    throw new Error(where + '의 붙임줄이 바로 앞 박의 같은 줄에 이어지지 않습니다.')
  if (note.hasBend || note.harmonicType || note.isTrill || note.ornament || note.isHammerPullOrigin ||
      note.slideInType || note.slideOutType || note.isLeftHandTapped || note.isLetRing || note.isGhost || note.isFingering)
    warn('벤드·하모닉스·슬라이드 등 음표에 붙은 주법')
  if (note.accentuated > 1) warn('강한 악센트와 테누토')
  return {
    string, fret, isTieDestination: note.isTieDestination, isDead: note.isDead, isStaccato: note.isStaccato,
    isPalmMute: note.isPalmMute, vibrato: note.vibrato, accentuated: note.accentuated === 1 ? 1 : 0,
  }
}

function pulses(bar, staff, number, warn) {
  if (bar.simileMark) throw new Error(number + '마디에 앞마디 반복 기호가 있습니다. 반복을 유지하려면 GP로 내보내세요.')
  const voices = bar.voices.filter(voice => !voice.isEmpty && voice.beats.length)
  if (!voices.length) return [{ value: fullRest(), heads: [] }]
  if (voices.length > 1) throw new Error(number + '마디에 여러 성부가 있습니다. 성부를 유지하려면 GP나 MusicXML로 내보내세요.')
  return voices[0].beats.map((beat, index) => {
    const where = number + '마디 ' + (index + 1) + '번째 박'
    if (beat.graceType || beat.deadSlapped)
      throw new Error(where + '의 꾸밈음 또는 데드 슬랩을 음가와 프렛으로 적을 수 없습니다.')
    if (beat.text || beat.lyrics?.length || beat.hasChord) warn('박에 붙은 글·가사·코드')
    if (beat.brushType || beat.pickStroke || beat.tap || beat.slap || beat.pop || beat.vibrato || beat.isTremolo ||
        beat.fade || beat.hasWhammyBar || beat.hasRasgueado || beat.golpe || beat.slashed)
      warn('스트로크·피킹 등 박에 붙은 주법')
    const heads = beat.notes.map(note => attack(note, staff, where, warn)).sort((a, b) => a.string - b.string)
    if (heads.some((note, i) => heads[i - 1]?.string === note.string))
      throw new Error(where + '의 같은 줄에 두 음을 적을 수 없습니다.')
    const value = beat.isFullBarRest ? fullRest() : beat.hasTuplet
      ? noteValue(beat.duration, beat.dots, beat.tupletNumerator, beat.tupletDenominator) : noteValue(beat.duration, beat.dots)
    return { value, heads, start: beat.displayStart, length: beat.displayDuration }
  })
}

function tabOf(score, index) {
  const track = score.tracks[index]
  if (!track || track.staves.length !== 1 || !track.staves[0].isStringed || track.staves[0].isPercussion)
    throw new Error('ASCII TAB은 줄과 프렛이 있는 보표 하나의 기타나 베이스 트랙을 선택하세요.')
  const staff = track.staves[0]
  if (!score.masterBars.length || score.masterBars.length !== staff.bars.length) throw new Error('TAB으로 옮길 마디를 확인하세요.')
  checkTuning(staff.tuning.map(() => ''), staff.tuning, staff.capo)
  const program = integer(track.playbackInfo.program, 0, 127, '악기 번호')
  const losses = new Map()
  let tempo = score.tempo
  const bars = score.masterBars.map((master, i) => {
    const number = i + 1
    const warn = label => { if (!losses.has(label)) losses.set(label, number) }
    if (master.isAnacrusis || master.isFreeTime) throw new Error(number + '마디가 못갖춘마디 또는 자유 박자입니다. GP로 내보내세요.')
    if (master.isRepeatStart || master.isRepeatEnd || master.alternateEndings || master.directions?.size)
      warn('반복·이동 기호')
    if (master.section || master.tripletFeel || master.fermata?.size || staff.bars[i].keySignature ||
        staff.bars[i].keySignatureType) warn('구간·조표·연주 지시')
    let startTempo = tempo
    for (const change of master.tempoAutomations.toSorted((a, b) => a.ratioPosition - b.ratioPosition)) {
      if (change.ratioPosition === 0) startTempo = change.value
      tempo = change.value
      if (change.ratioPosition !== 0 || change.isLinear) warn('마디 안의 빠르기 변화와 점진적인 변화')
    }
    const time = meter(master.timeSignatureNumerator, master.timeSignatureDenominator)
    const beats = pulses(staff.bars[i], staff, number, warn)
    const measure = { ...time, tempo: tempoBpm(startTempo), beats }
    verifyBar(measure, number)
    return measure
  })
  const warnings = Array.from(losses, ([label, number]) => number + '마디부터 ' + label + ' 표기를 생략합니다.')
  warnings.push('선택한 트랙의 기보를 한 번씩 적습니다. 셈여림·믹서 설정과 모든 주법을 보관하려면 GP도 저장하세요.')
  return { title: score.title, name: track.name, tuning: staff.tuning, capo: staff.capo, program, bars, warnings }
}

const flags = ['isDead', 'isStaccato', 'isPalmMute', 'isTieDestination']
function sameHead(a, b) {
  return a.string === b.string && a.fret === b.fret && flags.every(k => !!a[k] === !!b[k]) &&
    (a.vibrato ?? 0) === (b.vibrato ?? 0) && (a.accentuated ?? 0) === (b.accentuated ?? 0)
}

function samePulse(a, b) {
  const x = a.value, y = b.value
  return x.duration === y.duration && x.dots === y.dots && x.tupletNumerator === y.tupletNumerator &&
    x.tupletDenominator === y.tupletDenominator && a.heads.length === b.heads.length &&
    a.heads.every((head, i) => sameHead(head, b.heads[i]))
}

function verify(before, after) {
  if (before.capo !== after.capo || before.program !== after.program || before.tuning.length !== after.tuning.length ||
      before.tuning.some((pitch, i) => pitch !== after.tuning[i])) throw new Error('다시 읽은 악기·조율·카포가 다릅니다.')
  if (before.bars.length !== after.bars.length) throw new Error('다시 읽은 마디 수가 다릅니다.')
  for (const [i, bar] of before.bars.entries()) {
    const next = after.bars[i]
    if (bar.numerator !== next.numerator || bar.denominator !== next.denominator || bar.tempo !== next.tempo ||
        bar.beats.length !== next.beats.length || bar.beats.some((beat, j) => !samePulse(beat, next.beats[j])))
      throw new Error('다시 읽은 ' + (i + 1) + '마디의 박자·음가·줄·프렛 또는 주법이 달라졌습니다.')
  }
}

export function importAsciiTab(text, { engine, ...options }) {
  const plan = readTab(text, options)
  const score = makeScore(plan, engine.model)
  let bytes, reopened
  try {
    score.finish(new engine.Settings())
    bytes = new engine.exporter.Gp7Exporter().export(score)
    reopened = engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
  } catch (cause) {
    throw new Error('ASCII TAB의 GP 사본을 쓰고 다시 열지 못했습니다. ' + cause.message, { cause })
  }
  if (reopened.tracks.length !== 1) throw new Error('다시 연 GP의 트랙 수가 달라졌습니다.')
  verify(plan, tabOf(reopened, 0))
  return { bytes, score: reopened, warnings: plan.warnings }
}

export function exportAsciiTab(score, { track, barsPerLine = 4 }) {
  integer(track, 0, score.tracks.length - 1, '트랙 번호')
  integer(barsPerLine, 1, Number.MAX_SAFE_INTEGER, '한 단의 마디 수')
  const plan = tabOf(score, track)
  const text = writeTab(plan, barsPerLine)
  verify(plan, readTab(text, {}))
  return { text, warnings: plan.warnings }
}
