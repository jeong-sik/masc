import { checkedInstrument, tunings } from '../studio-sheet.mjs'
import { dynamics } from '../studio-dynamics.mjs'
import { pitchName } from './piano-roll.mjs'
import { barsSelection, selectionSpan } from './proposal-audition.mjs'
import { updateControl, writeLabel } from './studio-labels.mjs'

const choice = (text, value) => new Option(String(text), String(value))
const clefs = { treble8: '기타 𝄞 8vb', bass8: '베이스 𝄢 8vb', treble: '높은음자리표', bass: '낮은음자리표' }
const durationNames = ['온음표', '2분음표', '4분음표', '8분음표', '16분음표', '32분음표', '64분음표']

// Shared by the roll, engraved editor and the source score. These controls
// operate on the selection the musician sees, even without a Keeper.
export function scoreTools(host, actions) {
  host.innerHTML = `
    <div class="ms-group">
      <button data-tool="prev" aria-label="이전 마디">‹</button>
      <details class="ms-popover" data-tool="jump">
        <summary title="마디 번호로 구간 선택"><output data-tool="scope" aria-label="선택한 마디"></output>⌄</summary>
        <div>
          <form data-tool="chooseBars">
            <label>시작<input type="number" min="1" required data-tool="from"></label>
            <label>끝<input type="number" min="1" data-tool="until" placeholder="한 마디"></label>
            <button type="submit">이동</button>
          </form>
          <select aria-label="저장한 구간으로 이동" data-tool="sections"></select>
          <p data-tool="repeatHint" hidden>원본 악보는 반복 순서에 맞게 마디를 직접 고르세요.</p>
        </div>
      </details>
      <button data-tool="next" aria-label="다음 마디">›</button>
    </div>
    <button data-tool="loop" aria-pressed="false" aria-keyshortcuts="Shift+L" title="선택한 마디를 처음부터 반복 재생 (Shift+L)">↻ 선택 반복</button>
    <button data-tool="pick">구간 음표 선택</button>
    <button data-tool="clear" aria-keyshortcuts="Escape" title="음표와 마디 선택 해제 (Esc)">선택 해제</button>
    <button data-tool="properties" aria-keyshortcuts="I" title="선택한 음표의 속성 편집 (I)">음표 속성 I</button>
    <details data-tool="barMenu" class="ms-popover">
      <summary>마디</summary>
      <div>
        <form data-tool="insertForm">
          <label>마디 수<input data-tool="count" type="number" min="1" value="1" required></label>
          <div class="ms-group"><button type="submit" data-tool="before">앞에 삽입</button><button type="submit" data-tool="after">뒤에 삽입</button></div>
        </form>
        <div class="ms-group"><button data-tool="duplicate">구간 복제</button><button data-tool="remove">마디 삭제</button></div>
        <form data-tool="meterForm">
          <label>박자<input data-tool="beats" type="number" required min="1" max="255"> /
            <select data-tool="unit" aria-label="박자 단위"></select></label>
          <button type="submit">박자 변환</button>
        </form>
        <form data-tool="tempoForm"><label>BPM<input data-tool="bpm" type="number" min="0" step="any" required></label>
          <button type="submit">빠르기 적용</button>
        </form>
        <p>모든 트랙의 선택 마디에 적용합니다.<br>박자 변환은 마디 안의 음 길이도 맞춥니다.</p>
      </div>
    </details>
    <details class="ms-popover" data-tool="transform">
      <summary>음표 변환</summary>
      <div>
        <form data-tool="transposeForm"><label>반음<input type="number" data-tool="amount" value="1" min="-127" max="127" required></label><button type="submit">이조</button></form>
        <div class="ms-group"><button data-tool="octDown">−옥타브</button><button data-tool="octUp">+옥타브</button></div>
        <div class="ms-group"><button data-tool="reverse">시간 뒤집기</button><button data-tool="invert">음정 반전</button></div>
        <div class="ms-dynamics" role="group" aria-label="셈여림" data-tool="dynamics"></div>
        <form data-tool="dynamicForm">
          <label>처음<select data-tool="dynamicStart" aria-label="처음 셈여림"></select></label>
          <span aria-hidden="true">→</span>
          <label>끝<select data-tool="dynamicEnd" aria-label="끝 셈여림"></select></label>
          <button type="submit">점차 변경</button>
        </form>
        <p>고른 음표가 없으면 이 트랙에서<br>선택 마디에 시작한 음을 바꿉니다.</p>
      </div>
    </details>
    <details data-tool="settings" class="ms-popover">
      <summary>트랙 설정</summary>
      <div>
        <form data-tool="renameForm"><label>이름<input data-tool="name" required></label><button type="submit">변경</button></form>
        <div class="ms-group"><button data-tool="clone">트랙 복제</button><button data-tool="drop">트랙 삭제</button></div>
        <form data-tool="stringsForm" class="ms-tuning">
          <div><label>튜닝<select data-tool="preset"></select></label><label>음자리표<select data-tool="clef"></select></label></div>
          <label>개방현 MIDI · 1번 줄부터<input data-tool="open" required></label>
          <output data-tool="names"></output>
          <div><label>카포<input data-tool="capo" type="number" min="0" required></label>
            <label>프렛 수<input data-tool="frets" type="number" min="1" required></label></div>
          <button type="submit">음높이를 유지하고 운지 맞추기</button>
        </form>
      </div>
    </details>
    <button data-tool="convert" title="모든 트랙의 MIDI 연주를 새 곡으로 열고 원본을 남깁니다.">편집용 MIDI 사본</button>
    <div class="ms-note-palette" data-tool="palette" role="group" aria-label="입력 음가"></div>
    <details class="ms-popover ms-score-help" data-tool="help">
      <summary aria-label="악보 입력 방법">?</summary>
      <div>빈 곳을 눌러 커서를 놓고, TAB에서 프렛 번호를 입력한 뒤 Enter를 누르세요.
        빈 곳을 두 번 눌러도 음표가 생깁니다.<br>
        음표를 끌면 이동하고, 빈 곳을 끌면 마디가 선택됩니다.
        Shift로 여러 음을 고르고 Esc로 음표와 마디 선택을 풉니다. 반복은 유지됩니다.<br>
        ↑↓ 줄 이동 · Alt+↑↓ 같은 음의 다른 줄 · R 쉼표 · T 붙임줄 · Q 격자 맞춤 · Space 재생</div>
    </details>`
  const ui = Object.fromEntries([...host.querySelectorAll('[data-tool]')].map(el => [el.dataset.tool, el]))
  const menus = [...host.querySelectorAll('details')]
  const close = () => { for (const menu of menus) menu.open = false }
  let state
  function run(fn) {
    if (state?.busy) return
    try {
      fn()
      close()
    } catch (error) { actions.message(error.message) }
  }
  function on(name, fn) {
    const el = ui[name]
    if (el.tagName === 'FORM') el.onsubmit = e => { e.preventDefault(); run(() => fn(e.submitter)) }
    else el.onclick = () => run(fn)
  }
  ui.unit.append(...[1, 2, 4, 8, 16, 32, 64].map(unit => choice(unit, unit)))
  ui.preset.append(choice('직접 입력', ''), ...Object.keys(tunings).map(name => choice(name, name)))
  ui.clef.append(...Object.entries(clefs).map(([value, label]) => choice(label, value)))
  const readTuning = () => ui.open.value.trim().split(/[\s,]+/).filter(Boolean).map(Number)
  function showTuning() {
    const tuning = readTuning()
    const isSame = values => values.length === tuning.length && values.every((p, i) => p === tuning[i])
    ui.preset.value = Object.keys(tunings).find(name => isSame(tunings[name])) ?? ''
    ui.names.textContent = tuning.length && tuning.every(p => Number.isInteger(p) && p >= 0 && p <= 127)
      ? tuning.map(p => pitchName(p)).join(' · ') : '개방현 음높이는 0부터 127까지입니다.'
  }
  function currentSettings() {
    const { track, instrument, range, song } = state
    ui.name.value = track.name
    ui.open.value = instrument.tuning.join(' ')
    ui.capo.value = instrument.capo
    ui.frets.value = instrument.frets
    ui.clef.value = instrument.clef
    showTuning()
    const where = range?.startTick ?? 0
    ui.from.value = range?.firstBar ?? ''
    ui.until.value = range && range.lastBar !== range.firstBar ? range.lastBar : ''
    ui.chooseBars.hidden = !!song.bars?.length
    ui.repeatHint.hidden = !song.bars?.length
    ui.sections.hidden = !state.sections.length
    ui.sections.replaceChildren(choice('저장한 구간으로 이동', ''), ...state.sections.map((section, index) => {
      const span = selectionSpan(song, section.startTick, section.endTick - 1, state.horizon)
      const title = section.label ?? section.chord ?? section.tonic + ' ' + section.scale
      return choice((span ? span.firstBar + '–' + span.lastBar + ' · ' : '') + title, index)
    }))
    const meter = song.meters.findLast(item => item.tick <= where)
    ui.beats.value = meter.numerator
    ui.unit.value = String(meter.denominator)
    ui.bpm.value = String(Math.round(song.tempos.findLast(item => item.tick <= where).bpm * 100) / 100)
  }
  for (const menu of menus) menu.ontoggle = () => {
    if (!menu.open || !state) return
    for (const other of menus) if (other !== menu) other.open = false
    currentSettings()
  }
  host.addEventListener('keydown', event => { if (event.key === 'Escape') close() })
  host.addEventListener('focusout', event => { if (event.relatedTarget && !host.contains(event.relatedTarget)) close() })
  ui.open.oninput = showTuning
  ui.preset.onchange = () => {
    const name = ui.preset.value
    if (!name) return ui.open.select()
    ui.open.value = tunings[name].join(' ')
    ui.clef.value = name === 'Bass' || name === '5현 베이스' ? 'bass8' : 'treble8'
    showTuning()
  }
  on('prev', () => actions.go(-1))
  on('next', () => actions.go(1))
  function jump(range) {
    if (!range) throw new Error('곡에 있는 마디를 시작부터 끝 순서로 입력하세요.')
    actions.selectRange(range.startTick, range.endTick - 1)
    actions.seek(range.startTick)
  }
  on('chooseBars', () => {
    const first = ui.from.valueAsNumber, last = ui.until.value ? ui.until.valueAsNumber : first
    jump(barsSelection(state.song, first, last, state.horizon))
  })
  ui.sections.onchange = () => {
    if (ui.sections.value !== '') run(() => jump(state.sections[Number(ui.sections.value)]))
  }
  on('loop', actions.loop)
  on('pick', actions.pick)
  on('clear', actions.clearSelection)
  on('properties', actions.inspect)
  on('convert', actions.convert)
  on('insertForm', submit => actions.bars({ kind: 'insert', count: ui.count.valueAsNumber, after: submit === ui.after }))
  on('duplicate', () => actions.bars({ kind: 'duplicate' }))
  on('remove', () => actions.bars({ kind: 'delete' }))
  on('meterForm', () => actions.bars({ kind: 'meter', numerator: ui.beats.valueAsNumber, denominator: Number(ui.unit.value) }))
  on('tempoForm', () => actions.bars({ kind: 'tempo', bpm: ui.bpm.valueAsNumber }))
  on('transposeForm', () => actions.transform('transpose', ui.amount.valueAsNumber))
  on('octDown', () => actions.transform('transpose', -12))
  on('octUp', () => actions.transform('transpose', 12))
  on('reverse', () => actions.transform('reverse'))
  on('invert', () => actions.transform('invert'))
  for (const { mark, velocity } of dynamics) {
    const button = document.createElement('button')
    button.type = 'button'
    button.textContent = mark
    button.title = '셈여림 ' + mark + ' · 세기 ' + velocity
    button.dataset.dynamic = mark
    button.onclick = () => run(() => actions.transform('dynamics', { from: mark }))
    ui.dynamics.append(button)
    for (const select of [ui.dynamicStart, ui.dynamicEnd]) select.append(choice(mark, mark))
  }
  ui.dynamicStart.value = 'p'
  ui.dynamicEnd.value = 'f'
  on('dynamicForm', () => actions.transform('dynamics', { from: ui.dynamicStart.value, to: ui.dynamicEnd.value }))
  on('renameForm', () => actions.rename(ui.name.value.trim()))
  on('clone', actions.clone)
  on('drop', actions.drop)
  on('stringsForm', () => actions.tune(checkedInstrument({ tuning: readTuning(), clef: ui.clef.value,
    capo: ui.capo.valueAsNumber, frets: ui.frets.valueAsNumber })))
  const palette = durationNames.map((title, index) => {
    const button = document.createElement('button')
    button.type = 'button'
    button.title = title
    button.setAttribute('aria-label', title)
    button.textContent = String.fromCodePoint(index === 0 ? 0xe1d2 : 0xe1d3 + (index - 1) * 2)
    button.onclick = () => actions.rhythm(index)
    ui.palette.append(button)
    return button
  })
  return function draw(next) {
    if (!next || state?.song.id !== next.song.id || state?.song.revision !== next.song.revision || state?.track.id !== next.track.id ||
      state?.range?.startTick !== next.range?.startTick || state?.range?.endTick !== next.range?.endTick) close()
    state = next
    updateControl(host, { hidden: !next })
    if (!next) return
    const { range, loop, canStructure, canSetSection, isPart, writable, busy, track, horizon } = next
    if (host.inert !== busy) host.inert = busy
    writeLabel(ui.scope, !range ? (next.picked.size ? next.picked.size + '개 음' : '선택 없음') : (range.firstBar === range.lastBar
      ? range.firstBar : range.firstBar + '–' + range.lastBar) + '마디')
    updateControl(ui.loop, { disabled: !range,
      pressed: !!range && loop?.startTick === range.startTick && loop?.endTick === range.endTick })
    updateControl(ui.pick, { disabled: !range })
    updateControl(ui.clear, { disabled: !range && !next.picked.size && !next.entry })
    updateControl(ui.properties, { hidden: next.view !== 'score' || !writable, disabled: !next.picked.size })
    updateControl(ui.prev, { disabled: !range || !range.startTick })
    updateControl(ui.next, { disabled: !range || range.endTick >= horizon })
    updateControl(ui.barMenu, { hidden: !canStructure || !range })
    updateControl(ui.transform, { hidden: !writable || (!range && !next.picked.size) })
    updateControl(ui.convert, { hidden: canStructure })
    updateControl(ui.renameForm, { hidden: !isPart })
    updateControl(ui.drop, { disabled: !isPart || next.lastPart })
    updateControl(ui.clone, { disabled: !track.notes.length })
    updateControl(ui.stringsForm, { hidden: !canSetSection || track.channel === 9 || !writable })
    updateControl(ui.palette, { hidden: next.view !== 'score' || !writable })
    updateControl(ui.help, { hidden: next.view !== 'score' })
    for (const [index, button] of palette.entries()) {
      const { disabled, selected } = next.values[index]
      updateControl(button, { disabled, pressed: selected })
    }
  }
}
