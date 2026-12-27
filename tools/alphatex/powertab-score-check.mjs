import { gpifOffset } from './score-mix.mjs'

const same = (a, b) => a.length === b.length && a.every((value, i) => value === b[i])
function lost(where, item) {
  throw new Error('PowerTab의 ' + where + '에서 ' + item + ' 정보를 GP 사본으로 옮길 수 없습니다.')
}

function checkBar(master, plan) {
  const { where } = plan
  if (master.timeSignatureNumerator !== plan.numerator || master.timeSignatureDenominator !== plan.denominator ||
      master.isAnacrusis !== (plan.capacity !== plan.length) || master.calculateDuration() !== plan.length ||
      master.isRepeatStart !== plan.repeatStart || master.repeatCount !== plan.repeatCount)
    lost(where, '박자표·마디 길이·도돌이표')
  if ((master.section?.marker ?? '') !== (plan.section?.letter ?? '') ||
      (master.section?.text ?? '') !== (plan.section?.description ?? '')) lost(where, '구간 표식')
  const tempos = new Map(master.tempoAutomations.map(p => [Math.round(gpifOffset(master, p.ratioPosition)), p]))
  if (tempos.size !== plan.tempos.size || master.tempoAutomations.length !== tempos.size ||
      [...plan.tempos].some(([tick, { bpm, description }]) =>
        tempos.get(tick)?.value !== bpm || tempos.get(tick).text !== description)) lost(where, '빠르기')
}

function checkHead(model, beat, row, item, track) {
  const { where } = row
  const note = beat.getNoteOnString(track.tuning.length - item.string)
  const pitch = track.tuning[item.string] + track.capo + item.fret
  if (!note?.isStringed || note.fret !== item.fret || note.realValueWithoutHarmonic !== pitch ||
      !Number.isInteger(note.realValue) || note.realValue < 0 || note.realValue > 127 ||
      note.displayValueWithoutBend !== note.realValue + track.notationOffset)
    lost(where, '줄·프렛·실음·기보 음높이')
  if (note.isDead !== !!item.dead || note.isGhost !== !!item.ghost || note.isPalmMute !== !!row.palmMute ||
      note.isLetRing !== !!row.letRing || note.isStaccato !== !!row.staccato ||
      note.harmonicType !== (item.harmonic ? model.HarmonicType.Natural : model.HarmonicType.None) ||
      item.harmonic && note.harmonicValue !== item.fret) lost(where, '음표 주법')
  // alphaTab can silently remove an orphan connection or copy a fret
  // from the preceding note. Validate against the original PTB attack.
  if (note.isTieDestination !== !!item.tie || item.tie && (!note.tieOrigin ||
      note.tieOrigin.beat !== beat.previousBeat || note.tieOrigin.realValue !== note.realValue ||
      note.tieOrigin.string !== note.string || note.tieOrigin.tieDestination !== note))
    lost(where, '붙임줄')
  const next = note.hammerPullDestination
  if (note.isHammerPullOrigin !== !!(item.hammer || item.pullOff) ||
      item.hammer && !(next?.fret > note.fret) || item.pullOff && !(next?.fret < note.fret))
    lost(where, '해머온·풀오프')
  const slide = item.slide
  if (slide) {
    const enter = model.SlideInType, leave = model.SlideOutType
    if (slide.into >= 3 && !note.slideOrigin ||
        slide.into < 3 && [enter.None, enter.IntoFromBelow, enter.IntoFromAbove][slide.into] !== note.slideInType ||
        [leave.None, leave.Shift, leave.Legato, leave.OutDown, leave.OutUp][slide.out] !== note.slideOutType ||
        (slide.out === 1 || slide.out === 2) && !note.slideTarget)
      lost(where, '슬라이드 연결')
  }
}

function checkVoice(model, voice, line, track, master) {
  if (!line.length) {
    if (voice && !voice.isEmpty) lost(master.where, '빈 성부')
    return
  }
  if (!voice || voice.beats.length !== line.length || voice.calculateDuration() !== master.length)
    lost(master.where, '성부의 박 수나 길이')
  for (const [i, row] of line.entries()) {
    const beat = voice.beats[i]
    if (beat.duration !== row.duration || beat.dots !== row.dots || beat.notes.length !== row.notes.length ||
        beat.isEmpty || beat.isRest !== (row.notes.length === 0) || beat.hasTuplet !== !!row.tuplet ||
        row.tuplet && (beat.tupletNumerator !== row.tuplet.actual || beat.tupletDenominator !== row.tuplet.normal) ||
        row.tick !== undefined && (beat.playbackStart !== row.tick || beat.playbackDuration !== row.ticks))
      lost(row.where, '음가·쉼표·잇단음')
    for (const item of row.notes) checkHead(model, beat, row, item, track)
  }
}

export function checkPowerTabCopy(model, score, info, { parts, masters }, tracks) {
  for (const [key, value] of Object.entries(info)) if (score[key] !== value) lost('문서', '제목·저자·메모')
  if (score.tracks.length !== tracks.length || score.masterBars.length !== masters.length ||
      !same(score.systemsLayout, parts[0].layout)) lost('총보', '트랙·단·마디 수')
  for (const [i, master] of masters.entries()) checkBar(score.masterBars[i], master)
  for (const [index, plan] of tracks.entries()) {
    const track = score.tracks[index], staff = track.staves[0], info = track.playbackInfo
    if (track.name !== plan.name || track.staves.length !== 1 || staff.bars.length !== masters.length ||
        info.program !== plan.program || info.balance !== plan.balance || info.volume !== plan.volume ||
        staff.capo !== plan.capo || staff.displayTranspositionPitch !== -plan.notationOffset ||
        !staff.showStandardNotation || !staff.showTablature || !same(staff.tuning, plan.tuning) ||
        plan.tuningName && plan.tuningName !== staff.tuningName ||
        !same(track.systemsLayout, plan.layout)) lost(plan.name, '트랙 설정·조율·카포')
    for (const [i, lines] of plan.bars.entries()) {
      const bar = staff.bars[i], master = masters[i]
      if (bar.clef !== (plan.clefs[i] === 'bass' ? model.Clef.F4 : model.Clef.G2) ||
          bar.keySignature !== master.keySignature || bar.keySignatureType !== Number(master.minor))
        lost(master.where, '음자리표·조표·표시 이조')
      for (const [voice, line] of lines.entries()) checkVoice(model, bar.voices[voice], line, plan, master)
    }
  }
}
