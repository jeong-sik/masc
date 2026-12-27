import { tunings } from '../studio-sheet.mjs'
import { importAsciiTab, inspectAsciiTab } from './ascii-tab.mjs'
import { pitchOf, stringName } from './ascii-tab-values.mjs'
import { drawWrittenScore } from './gp-preview.mjs'
import { instrumentOptions } from './instruments.mjs'

function matchingTunings({ labels }) {
  return Object.entries(tunings).filter(([, pitches]) => pitches.length === labels.length &&
    labels.every((label, index) => {
      if (!label) return true
      const { pitchClass, midi } = pitchOf(label)
      return midi === null ? pitches[index] % 12 === pitchClass : pitches[index] === midi
    }))
}
const named = pitches => pitches.map(pitch => stringName(pitch, true)).join(' ')
function layout(host) {
  const dialog = document.createElement('dialog')
  dialog.className = 'ms-tab-import'
  dialog.setAttribute('role', 'dialog')
  dialog.setAttribute('aria-modal', 'true')
  dialog.setAttribute('aria-label', '텍스트 TAB 가져오기')
  dialog.innerHTML = `
    <header><strong>텍스트 TAB 가져오기</strong><button data-tab="close">닫기</button></header>
    <section>
      <label>텍스트 TAB<textarea data-tab="source" rows="8" wrap="off" spellcheck="false"
        placeholder="마디선 |과 프렛 번호가 있는 TAB을 붙여넣으세요."></textarea></label>
      <button data-tab="read">줄과 마디 읽기</button>
      <form data-tab="settings" hidden>
        <strong data-tab="info"></strong>
        <label>곡 이름<input data-tab="title" required></label>
        <label>악기<select data-tab="program"></select></label>
        <label>조율<select data-tab="preset"></select></label>
        <label>1번 줄부터 개방현<input data-tab="tuning" required spellcheck="false" placeholder="E4 B3 G3 D3 A2 E2"></label>
        <div>
          <label>카포<input data-tab="capo" type="number" min="0" max="127" required></label>
          <label>첫 박자<input data-tab="numerator" type="number" min="1" max="255" required></label>
          <label>분모<select data-tab="denominator"></select></label>
          <label>BPM<input data-tab="tempo" type="number" min="10" max="999" required></label>
        </div>
        <div data-tab="rhythm">
          <label>기본 음가<select data-tab="duration"></select></label>
          <label>한 박 칸의 글자 수<input data-tab="columns" type="number" min="0" required></label>
        </div>
        <p data-tab="hint"></p>
        <button type="submit" data-tab="preview">오선보와 TAB 미리보기</button>
      </form>
    </section>
    <div class="ms-score" tabindex="0" data-tab="paper" aria-label="변환한 악보"></div>
    <footer>
      <output role="status" data-tab="message"></output>
      <button class="ms-primary" data-tab="apply" disabled>GP 사본으로 열기</button>
    </footer>`
  const ui = Object.fromEntries([...dialog.querySelectorAll('[data-tab]')].map(el => [el.dataset.tab, el]))
  ui.program.append(...instrumentOptions(false))
  for (const value of [1, 2, 4, 8, 16, 32, 64, 128, 256]) {
    ui.duration.add(new Option(value === 1 ? '온음표' : value + '분음표', String(value)))
    if (value <= 64) ui.denominator.add(new Option(String(value), String(value)))
  }
  host.append(dialog)
  return { ui, dialog }
}

export function openAsciiImport(host, { bridge, source = '', name = 'TAB', accept, closed }) {
  const { ui, dialog } = layout(host)
  let prepared = null, disposed = false, pending = false
  const active = () => !disposed && !bridge.signal.aborted
  const report = (message, error = false) => {
    ui.message.textContent = message
    ui.message.classList.toggle('is-error', error)
  }
  function clear() {
    prepared = null
    ui.apply.disabled = true
    ui.paper.replaceChildren()
    report('')
  }
  function read() {
    clear()
    ui.settings.hidden = true
    try {
      const info = inspectAsciiTab(ui.source.value)
      const presets = matchingTunings(info)
      ui.preset.replaceChildren()
      if (info.tuning) ui.preset.add(new Option('파일 조율', named(info.tuning)))
      else {
        for (const [label, tuning] of presets) ui.preset.add(new Option(label, named(tuning)))
        ui.preset.add(new Option('직접 입력', ''))
      }
      ui.preset.disabled = ui.tuning.readOnly = !!info.tuning
      ui.tuning.value = ui.preset.value
      ui.info.textContent = info.strings + '현 · ' + info.bars + '마디 · ' + info.notes + '음'
      ui.title.value = info.title || name
      const bass = presets[0]?.[0] === 'Bass' || presets[0]?.[0] === '5현 베이스'
      ui.program.value = String(info.program ?? (bass ? 33 : 25))
      ui.capo.value = String(info.capo ?? 0)
      ui.numerator.value = String(info.numerator ?? 4)
      ui.denominator.value = String(info.denominator ?? 4)
      ui.tempo.value = String(info.tempo ?? 120)
      ui.rhythm.hidden = info.timed
      ui.duration.value = '4'
      ui.columns.value = '0'
      ui.hint.textContent = info.timed ? '파일의 Rhythm 행에서 음가와 쉼표를 읽습니다.'
        : '글자 수가 0이면 음마다 같은 길이를 부여합니다. 양수이면 그 너비마다 한 칸을 세고 빈 칸을 쉽니다.'
      ui.settings.hidden = false
      report([...info.warnings, '조율과 음가를 확인하고 미리보기를 누르세요.'].join(' '))
    } catch (error) { report(error.message, true) }
  }
  function preview(event) {
    event.preventDefault()
    clear()
    try {
      const title = ui.title.value.trim()
      if (!title) throw new Error('곡 이름을 입력하세요.')
      const tuning = ui.tuning.value.trim().split(/\s+/u).map(label => {
        const { midi } = pitchOf(label)
        if (midi === null) throw new Error('개방현 이름 뒤에 옥타브를 적으세요. 예를 들어 E4처럼 적습니다.')
        return midi
      })
      const result = importAsciiTab(ui.source.value, {
        engine: bridge.notationEngine, title, tuning, program: Number(ui.program.value),
        capo: ui.capo.valueAsNumber, numerator: ui.numerator.valueAsNumber,
        denominator: Number(ui.denominator.value), tempo: ui.tempo.valueAsNumber,
        duration: Number(ui.duration.value), columns: ui.columns.valueAsNumber,
      })
      drawWrittenScore(ui.paper, bridge.drawScore, result.score, 0, 'score-tab')
      prepared = { name: title.replace(/[\u0000-\u001f/\\]/gu, '-') + '.gp', bytes: result.bytes }
      ui.apply.disabled = false
      report([...result.warnings, 'GP로 바꾼 사본만 보관함에 저장합니다.'].join(' '))
      ui.paper.focus()
    } catch (error) { report(error.message, true) }
  }
  function destroy() {
    if (disposed) return
    disposed = true
    bridge.signal.removeEventListener('abort', destroy)
    dialog.onclose = null
    dialog.remove()
    closed()
  }
  ui.source.value = source
  ui.source.oninput = () => { clear(); ui.settings.hidden = true }
  ui.read.onclick = read
  ui.settings.onsubmit = preview
  ui.settings.oninput = ui.settings.onchange = clear
  ui.preset.onchange = () => { ui.tuning.value = ui.preset.value; ui.tuning.focus() }
  ui.tuning.oninput = () => { ui.preset.value = '' }
  ui.apply.onclick = async () => {
    if (!prepared || pending || !active()) return
    pending = ui.close.disabled = ui.apply.disabled = ui.read.disabled = ui.source.disabled = ui.settings.inert = true
    report('보관함에 저장합니다.')
    try {
      await accept(prepared)
      destroy()
    } catch (error) {
      if (active()) {
        report(error.message, true)
        pending = ui.close.disabled = ui.apply.disabled = ui.read.disabled = ui.source.disabled = ui.settings.inert = false
      }
    }
  }
  ui.close.onclick = destroy
  dialog.oncancel = event => { event.preventDefault(); if (!pending) destroy() }
  dialog.onclose = destroy
  dialog.onkeydown = event => event.stopPropagation()
  try { dialog.showModal() } catch (error) { dialog.remove(); throw error }
  bridge.signal.addEventListener('abort', destroy, { once: true })
  if (source) read()
  else ui.source.focus()
  return { destroy }
}
