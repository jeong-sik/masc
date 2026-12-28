import { beatIn, isBeatRange, passageName } from './gp-beat-selection.mjs'
import { barreOptions, beamOptions, markNotation, notationFields, stemOptions } from './gp-notation.mjs'
import { makeOption } from './gp-option.mjs'
import { writtenInstrument } from './gp-transpose-instrument.mjs'

function menu(node, options, current) {
  for (const [id, title] of Object.entries(options)) node.append(makeOption(title, id))
  node.value = current
}
function clock(value) {
  const seconds = Math.floor(value / 1000)
  return Math.floor(seconds / 60) + ':' + String(seconds % 60).padStart(2, '0')
}

export function notationTools({ host, tree, score, pos, place, engine, apply }) {
  if (!place.pulse) {
    const hint = document.createElement('p')
    hint.textContent = '기호를 넣을 박을 선택하세요.'
    host.append(hint)
    return
  }
  const beat = beatIn(score, pos), now = notationFields(beat, engine)
  const area = document.createElement('fieldset')
  area.innerHTML = `<legend></legend>
    <button type="button" data-gp-action="notationSlash">리듬 슬래시</button>
    <label>기둥 방향<select data-gp-field="stemMode"></select></label>
    <button type="button" data-gp-action="notationStem">기둥 적용</button>
    <label>빔<select data-gp-field="beamMode"></select></label>
    <button type="button" data-gp-action="notationBeam">빔 적용</button>
    <small>한 박은 같은 마디의 다음 박과, 여러 박은 선택한 박끼리 묶거나 나눕니다.</small>`
  host.append(area)
  const field = key => area.querySelector('[data-gp-field="' + key + '"]')
  const button = key => area.querySelector('[data-gp-action="' + key + '"]')
  const point = (pos.bar + 1) + '마디 ' + (pos.beat + 1) + '번째 박'
  const multiple = isBeatRange(pos) || pos.anchor !== undefined && pos.anchor !== pos.bar
  area.querySelector('legend').textContent = (multiple ? passageName(pos) : point) + ' · 기보'
  const write = (key, value) => apply(markNotation(pos, key, value))
  menu(field('stemMode'), stemOptions, now.stem)
  menu(field('beamMode'), beamOptions, now.beam)
  button('notationStem').onclick = () => write('stem', field('stemMode').value)
  button('notationBeam').onclick = () => write('beam', field('beamMode').value)
  button('notationSlash').setAttribute('aria-pressed', String(beat.slashed))
  button('notationSlash').textContent = beat.slashed ? '슬래시 해제' : '리듬 슬래시'
  button('notationSlash').onclick = () => write('slash', !beat.slashed)

  if (place.staff.isStringed || beat.isBarre) {
    area.insertAdjacentHTML('beforeend', `
      <label>바레 종류<select data-gp-field="barreShape"></select></label>
      <label>프렛<input type="number" min="1" step="1" data-gp-field="barreFret"></label>
      <button type="button" data-gp-action="notationBarre">바레 적용</button>`)
    const shape = field('barreShape'), fret = field('barreFret')
    menu(shape, barreOptions, now.shape)
    try {
      const instrument = writtenInstrument(tree, score, pos)
      if (instrument) {
        fret.max = String(instrument.frets - instrument.capo)
        if (instrument.capo) fret.parentElement.firstChild.textContent = '카포 기준 프렛'
      }
    } catch (error) {
      const hint = document.createElement('p')
      hint.textContent = error.message
      area.append(hint)
    }
    if (!fret.max || Number(fret.max) < 1)
      for (const option of shape.options) option.disabled = option.value !== 'none'
    fret.value = String(beat.isBarre ? now.fret : 1)
    shape.onchange = () => { fret.disabled = shape.value === 'none' }
    shape.onchange()
    button('notationBarre').onclick = () => write('barre', { shape: shape.value, fret: fret.valueAsNumber })
  }

  const timer = document.createElement('fieldset')
  timer.innerHTML = `<legend></legend><button type="button" data-gp-action="timer"></button>
    <button type="button" data-gp-action="removeTimer">시간 해제</button>
    <small>반복 구간은 처음 연주할 때의 시간을 표시합니다.</small>`
  host.append(timer)
  timer.querySelector('legend').textContent = point + ' · 경과 시간' +
    (beat.showTimer && beat.timer !== null ? ' ' + clock(beat.timer) : '')
  const add = timer.querySelector('[data-gp-action=timer]'), off = timer.querySelector('[data-gp-action=removeTimer]')
  add.textContent = beat.showTimer ? '시간 다시 계산' : '시간 표시'
  add.onclick = () => write('timer', true)
  off.disabled = !beat.showTimer
  off.onclick = () => write('timer', false)
}
