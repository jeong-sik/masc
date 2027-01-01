import { drumChannel, movedTonic, semitonesTo, tonics } from './harmony.mjs'
import { keyLabel, signedKeys } from './key-signature.mjs'
import { activeKeys } from './score-numbered.mjs'
import { updateControl, writeLabel } from './studio-labels.mjs'
import { closeOnFocusExit } from './menu-place.mjs'
import { insertKey, takeKey } from './context-menu.mjs'

const units = [1, 2, 4, 8, 16, 32, 64]
const meters = ['2/4', '3/4', '4/4', '6/8']
const written = tonic => tonic.replace('b', '♭').replace('#', '♯')
const ideas = ['리듬을 더 잘게', '멜로디를 꾸며서', '더 단순하게', '마지막 박에 필인을 넣어서', '분위기를 어둡게']
const drumIdeas = ['리듬을 더 잘게', '고스트 노트를 넣어서', '더 단순하게', '마지막 박에 필인을 넣어서', '하프타임으로']
const semitones = by => by === 0 ? '같은 조' : Math.abs(by) + '반음 ' + (by < 0 ? '아래' : '위')

// What can be done to the notes or the bars that are picked. The row stays there
// with a hint when nothing is, so that a click does not shift the score.
export function scoreEditBar(host, actions) {
  host.innerHTML = `
    <output data-edit="scope" aria-label="고른 자리"></output>
    <button data-edit="toBars" aria-keyshortcuts="M" title="고른 음이 있는 마디 전체를 선택합니다 (M)">마디 선택 M</button>
    <button type="button" data-edit="ask" aria-keyshortcuts="K" title="고른 마디에 관해 질문 쓰기 (K)" hidden>Keeper에게 묻기 K</button>
    <button type="button" data-edit="jumpCopy" aria-keyshortcuts="J" hidden></button>
    <span data-edit="hint">음을 누르면 길이와 높이를, 빈 곳이나 마디 번호를 누르면 마디를 여기서 바꿉니다.</span>
    <span data-edit="original">원본 연주는 그대로 두고 사본에서 고칩니다.</span>
    <button data-tool="convert" title="모든 트랙의 MIDI 연주를 새 곡으로 열고 원본을 남깁니다">편집용 MIDI 사본 만들기</button>
    <div class="ms-group ms-joined" data-edit="notes" role="group" aria-label="고른 음">
      <button data-edit="shorter" title="길이를 절반으로 ( + · [ )">짧게</button>
      <button data-edit="longer" title="길이를 두 배로 ( - · ] ) · 음 끝을 끌어도 됩니다">길게</button>
      <button data-edit="dot" title="점을 붙이거나 뗍니다 ( . )">점</button>
      <button data-edit="hold" title="다음 박까지 붙임줄로 이어서 울립니다 (L · T)">다음 박까지 잇기</button>
      <button data-edit="rest" title="음을 쉼표로 바꿉니다 (R)">쉼표</button>
      <button data-edit="down" title="반음 내리기 (↓)">반음 ↓</button>
      <button data-edit="up" title="반음 올리기 (↑)">반음 ↑</button>
      <button data-edit="slide" aria-pressed="false" title="같은 줄의 다음 음까지 미끄러집니다. 한 번 더 누르면 풀립니다 (S)">슬라이드</button>
      <button data-edit="hammer" aria-pressed="false" title="같은 줄의 다음 음을 피크 없이 울립니다. 낮아지면 풀오프입니다. 한 번 더 누르면 풀립니다 (H)">해머온</button>
      <button data-edit="repeat" title="고른 음을 바로 뒤 박부터 한 번 더 넣습니다 (⌘D·Ctrl+D)">음 복제</button>
    </div>
    <div class="ms-group ms-joined" data-edit="beat" role="group" aria-label="박">
      <button data-edit="again" title="방금 넣은 음이나 고른 음을 바로 뒤에 한 번 더 넣습니다 (C)">되풀이</button>
      <button data-edit="room" title="쉼표를 끼우고 뒤의 음을 밉니다 (${insertKey})">박 끼우기</button>
      <button data-edit="close" title="박을 빼고 그 마디의 뒤를 당깁니다 (${takeKey})">박 빼기</button>
    </div>
    <div class="ms-group ms-joined" data-edit="bars" role="group" aria-label="고른 마디">
      <button data-edit="before" title="고른 마디 수만큼 빈 마디를 앞에 넣습니다">＋ 앞에</button>
      <button data-edit="after" title="고른 마디 수만큼 빈 마디를 뒤에 넣습니다">＋ 뒤에</button>
      <button data-edit="pasteBetween" title="복사한 만큼 새 마디를 앞에 넣고 붙입니다">사이에 붙여넣기</button>
      <button data-tool="duplicate" title="고른 마디를 바로 뒤에 한 번 더 넣습니다 (⌘D·Ctrl+D)">마디 복제</button>
      <button data-edit="remove" title="모든 트랙에서 고른 마디를 지우고 뒤를 당깁니다">마디 삭제</button>
    </div>
    <button data-edit="compare" title="지금 모습을 A로 둡니다. 악보에서 B를 누르면 사본을 바로 편집합니다.">A/B 비교</button>
    <details class="ms-popover" data-edit="meterMenu">
      <summary>박자 <span data-edit="meterNow"></span></summary>
      <div>
        <div class="ms-group" data-edit="meterChoices" role="group" aria-label="자주 쓰는 박자"></div>
        <form data-edit="meterForm">
          <label>박자<input data-edit="beats" type="number" required min="1" max="255"> /
            <select data-edit="unit" aria-label="박자 단위"></select></label>
          <div class="ms-group"><button type="submit">고른 마디만</button><button type="submit" data-edit="meterOn">여기부터 끝까지</button></div>
        </form>
        <p>음 길이는 그대로 두고 마디선을 다시 긋습니다.</p>
        <form data-edit="tempoForm"><label>BPM<input data-edit="bpm" type="number" min="0" step="any" required></label>
          <button type="submit">빠르기 적용</button></form>
      </div>
    </details>
    <details class="ms-popover" data-edit="signMenu">
      <summary>조표 <span data-edit="signNow"></span></summary>
      <div>
        <form data-edit="signForm">
          <label>조<select data-edit="sign" aria-label="조와 조표" required></select></label>
          <div class="ms-group"><button type="submit" data-edit="signOn">여기부터 끝까지</button><button type="submit">고른 마디만</button></div>
        </form>
        <p>음은 그대로 두고 조표만 바꿉니다.<br>음까지 옮기려면 「조 옮기기」를 쓰세요.</p>
      </div>
    </details>
    <details class="ms-popover" data-edit="keyMenu">
      <summary>조 옮기기</summary>
      <div>
        <form data-edit="keyForm">
          <label>지금<select data-edit="keyFrom" aria-label="지금 으뜸음"></select></label><span aria-hidden="true">→</span>
          <label>바꿀 조<select data-edit="keyTo" aria-label="바꿀 으뜸음"></select></label>
          <button type="submit">옮기기</button>
        </form>
        <output data-edit="keyBy"></output>
        <p>드럼을 뺀 모든 트랙의 고른 마디를<br>함께 옮깁니다. 이 트랙만 옮기려면<br>「음표 변환」의 이조를 쓰세요.</p>
      </div>
    </details>
    <details class="ms-popover" data-edit="varyMenu">
      <summary>Keeper 변주</summary>
      <div>
        <div class="ms-group" data-edit="ideas" role="group" aria-label="자주 쓰는 변주"></div>
        <form data-edit="varyForm">
          <textarea data-edit="wish" rows="2" required aria-label="어떻게 바꿀지" placeholder="예: 마지막 박에 셋잇단을 넣어 줘"></textarea>
          <label>Keeper<select data-edit="keeper" required></select></label>
          <button type="submit" class="ms-primary" data-edit="varySend" disabled>맡기기</button>
        </form>
        <p data-edit="varyHint" role="status"></p>
      </div>
    </details>`
  const ui = Object.fromEntries([...host.querySelectorAll('[data-edit]')].map(el => [el.dataset.edit, el]))
  for (const name of ['duplicate', 'convert']) ui[name] = host.querySelector('[data-tool=' + name + ']')
  const menus = [ui.meterMenu, ui.signMenu, ui.keyMenu, ui.varyMenu]
  const only = kept => { for (const menu of menus) if (menu !== kept) menu.open = false }
  const close = () => only(null)
  let state
  function run(fn, byPointer) {
    if (state?.busy) return
    try {
      fn()
      close()
      // After a click the keyboard goes on with the score. A key that pressed
      // the button stays on it, for the next press.
      if (byPointer) actions.focus()
    } catch (error) { actions.message(error.message) }
  }
  function on(name, fn) {
    const el = ui[name]
    if (el.tagName === 'FORM') el.onsubmit = event => { event.preventDefault(); run(() => fn(event.submitter), true) }
    else el.onclick = event => run(fn, event.detail > 0)
  }
  const count = () => state.range.lastBar - state.range.firstBar + 1
  for (const name of ['shorter', 'longer', 'dot']) on(name, () => actions.lengthen(name))
  on('hold', () => actions.command('tie'))
  on('rest', () => actions.command('rest'))
  on('repeat', actions.repeat)
  for (const name of ['again', 'room', 'close', 'slide', 'hammer']) on(name, () => actions.command(name))
  on('down', () => actions.transform('transpose', -1))
  on('up', () => actions.transform('transpose', 1))
  on('pasteBetween', actions.pasteBetween)
  on('before', () => actions.bars({ kind: 'insert', count: count(), after: false }))
  on('after', () => actions.bars({ kind: 'insert', count: count(), after: true }))
  on('duplicate', () => actions.bars({ kind: 'duplicate' }))
  on('remove', () => actions.bars({ kind: 'delete' }))
  on('compare', actions.compare)
  on('toBars', actions.editBar)
  on('jumpCopy', actions.jumpCopy)
  // Let the question keep focus, including after a pointer click.
  ui.ask.onclick = () => { close(); actions.ask() }
  on('convert', actions.convert)
  ui.unit.append(...units.map(unit => new Option(String(unit), String(unit))))
  ui.meterChoices.append(...meters.map(text => {
    const button = document.createElement('button')
    button.type = 'button'
    button.textContent = text
    button.onclick = () => { [ui.beats.value, ui.unit.value] = text.split('/') }
    return button
  }))
  on('meterForm', submit => actions.bars({ kind: 'meter', numerator: ui.beats.valueAsNumber, denominator: Number(ui.unit.value) },
    submit === ui.meterOn))
  on('tempoForm', () => actions.bars({ kind: 'tempo', bpm: ui.bpm.valueAsNumber }))
  const keyAt = tick => activeKeys(state.song, state.sections).findLast(row => row.tick <= tick)?.key ?? null
  ui.sign.append(...signedKeys.map((keys, minor) => {
    const group = document.createElement('optgroup')
    group.label = minor ? '단조' : '장조'
    group.append(...keys.map(({ tonic, scale, label }) => new Option(label, tonic + ' ' + scale)))
    return group
  }))
  on('signForm', submit => {
    const [tonic, scale] = ui.sign.value.split(' ')
    actions.setKey({ tonic, scale }, submit === ui.signOn)
  })
  ui.signMenu.ontoggle = () => {
    if (!ui.signMenu.open || !state?.range) return
    only(ui.signMenu)
    const key = keyAt(state.range.startTick)
    // A key outside the list, such as a mode, leaves the choice open.
    ui.sign.value = key ? key.tonic + ' ' + key.scale : ''
  }
  const distance = () => semitonesTo(ui.keyFrom.value, ui.keyTo.value)
  function showKeys(from, scale) {
    ui.keyFrom.replaceChildren(...tonics.map(name => new Option(written(name), name)))
    ui.keyFrom.value = from
    // One name for each of the twelve keys, spelled for this scale.
    const names = Array.from({ length: 12 }, (_, by) => by ? movedTonic(from, by, scale) : from)
    ui.keyTo.replaceChildren(...names.map(name => new Option(written(name), name)))
    ui.keyTo.value = from
    writeLabel(ui.keyBy, semitones(0))
  }
  ui.keyFrom.onchange = () => showKeys(ui.keyFrom.value, keyAt(state.range.startTick)?.scale ?? 'major')
  ui.keyTo.onchange = () => writeLabel(ui.keyBy, semitones(distance()))
  on('keyForm', () => actions.moveKey(distance()))
  ui.meterMenu.ontoggle = () => {
    if (!ui.meterMenu.open || !state?.range) return
    only(ui.meterMenu)
    const { song, range } = state, meter = song.meters.findLast(row => row.tick <= range.startTick)
    ui.beats.value = meter.numerator
    ui.unit.value = String(meter.denominator)
    ui.bpm.value = String(Math.round(song.tempos.findLast(row => row.tick <= range.startTick).bpm * 100) / 100)
  }
  ui.keyMenu.ontoggle = () => {
    if (!ui.keyMenu.open || !state?.range) return
    only(ui.keyMenu)
    const key = keyAt(state.range.startTick)
    showKeys(key?.tonic ?? 'C', key?.scale ?? 'major')
  }
  const showIdeas = drums => ui.ideas.replaceChildren(...(drums ? drumIdeas : ideas).map(text => {
    const button = document.createElement('button')
    button.type = 'button'
    button.textContent = text
    button.onclick = () => { ui.wish.value = [ui.wish.value.trim(), text].filter(Boolean).join(', ') }
    return button
  }))
  // The Keepers that this song is shared with, read each time the menu opens.
  let roster, chosen = '', invited = [], sending = false
  function syncRecipient() {
    updateControl(ui.keeper, { disabled: sending || !invited.length })
    updateControl(ui.varySend, { disabled: sending || !chosen || chosen !== ui.keeper.value || !invited.includes(chosen) })
  }
  function resetRoster() {
    invited = []
    ui.keeper.replaceChildren(new Option('선택하세요', ''))
    syncRecipient()
  }
  ui.keeper.onchange = () => {
    chosen = invited.includes(ui.keeper.value) ? ui.keeper.value : ''
    syncRecipient()
  }
  ui.varyMenu.ontoggle = async () => {
    roster?.abort()
    resetRoster()
    if (!ui.varyMenu.open || !state?.range) return
    only(ui.varyMenu)
    showIdeas(state.track.channel === drumChannel)
    const read = roster = new AbortController()
    writeLabel(ui.varyHint, '이 곡에 초대한 Keeper를 읽는 중입니다.')
    try {
      const names = await actions.keepers(read.signal)
      if (read.signal.aborted || !ui.varyMenu.open) return
      invited = names
      if (!invited.includes(chosen)) chosen = ''
      ui.keeper.append(...invited.map(name => new Option(name, name)))
      ui.keeper.value = chosen
      syncRecipient()
      writeLabel(ui.varyHint, names.length ? 'Keeper를 고르면 저장하고 맡길 수 있습니다. 답이 오면 원곡과 비교해 듣고 고른 마디에 바꿔 넣습니다.'
        : '이 곡에 초대한 Keeper가 없습니다. 「Keeper와 작업」에서 먼저 초대하세요.')
    } catch (error) { if (!read.signal.aborted) writeLabel(ui.varyHint, error.message) }
  }
  // Saving comes first and takes a while. The words stay until the request is kept,
  // so that one that fails can be sent again.
  ui.varyForm.onsubmit = async event => {
    event.preventDefault()
    const keeper = ui.keeper.value, wish = ui.wish.value.trim()
    if (sending || !ui.varyMenu.open || !state?.range || state.busy || !state.canVary
      || !keeper || keeper !== chosen || !invited.includes(keeper) || !wish) return
    sending = true
    syncRecipient()
    writeLabel(ui.varyHint, '저장하고 맡기는 중입니다.')
    try {
      await actions.vary({ keeper, wish })
      if (ui.wish.value.trim() === wish) ui.wish.value = ''
      close()
    } catch (error) { writeLabel(ui.varyHint, error.message) }
    finally { sending = false; syncRecipient() }
  }
  host.addEventListener('keydown', event => {
    if (event.key !== 'Escape' || !menus.some(menu => menu.open)) return
    event.preventDefault()
    close()
  })
  closeOnFocusExit(host, close)
  function draw(next) {
    if (state?.song.id !== next?.song.id) {
      roster?.abort()
      chosen = ''
      resetRoster()
    }
    if (!next || state?.song.id !== next.song.id || state?.range?.startTick !== next.range?.startTick ||
      state?.range?.endTick !== next.range?.endTick) close()
    state = next
    updateControl(host, { hidden: !next })
    if (!next) return
    const { range, picked, writable, canStructure, busy, copied } = next
    if (host.inert !== busy) host.inert = busy
    const notes = picked.size > 0, bars = !notes && !!range
    updateControl(ui.jumpCopy, { hidden: !next.jump })
    if (next.jump) {
      const { bars: { firstBar, lastBar }, ids, track } = next.jump
      const label = ids.length ? '음 ' + ids.length + '개' : (firstBar === lastBar ? firstBar : firstBar + '–' + lastBar) + '마디'
      writeLabel(ui.jumpCopy, '↩ ' + label + ' J')
      const title = next.tracks.find(t => t.id === track)?.name
      const hint = (title ? title + ' · ' : '') + label + '로 이동 (J). 다시 누르면 돌아옵니다.'
      if (ui.jumpCopy.title !== hint) {
        ui.jumpCopy.title = hint
        ui.jumpCopy.setAttribute('aria-label', hint)
      }
    }
    writeLabel(ui.scope, notes ? '음 ' + picked.size + '개' : bars
      ? (range.firstBar === range.lastBar ? range.firstBar : range.firstBar + '–' + range.lastBar) + '마디' : '')
    updateControl(ui.scope, { hidden: !notes && !bars })
    updateControl(ui.ask, { hidden: !next.canAsk })
    updateControl(ui.hint, { hidden: notes || bars || !writable })
    updateControl(ui.original, { hidden: writable })
    updateControl(ui.convert, { hidden: canStructure || notes && writable })
    updateControl(ui.notes, { hidden: !notes || !writable })
    updateControl(ui.beat, { hidden: !notes && !bars || !writable })
    updateControl(ui.hold, { disabled: !next.canTie })
    for (const name of ['slide', 'hammer']) {
      updateControl(ui[name], { hidden: !next.canSetSection || !next.fretboard.stringed })
      ui[name].setAttribute('aria-pressed', String([...picked].some(id => next.fretboard.joins.get(id) === name)))
    }
    updateControl(ui.toBars, { hidden: !notes || !range })
    updateControl(ui.pasteBetween, { hidden: copied !== 'bars' })
    updateControl(ui.bars, { hidden: !bars || !canStructure })
    updateControl(ui.compare, { hidden: !bars || !writable || !!next.takes || range.endTick > next.songEnd })
    updateControl(ui.meterMenu, { hidden: !bars || !canStructure })
    updateControl(ui.keyMenu, { hidden: !bars || !canStructure })
    updateControl(ui.signMenu, { hidden: !bars || !next.canSetSection })
    updateControl(ui.varyMenu, { hidden: !bars || !writable || !next.canVary })
    if (bars) {
      const meter = next.song.meters.findLast(row => row.tick <= range.startTick)
      writeLabel(ui.meterNow, meter.numerator + '/' + meter.denominator)
      const key = keyAt(range.startTick)
      writeLabel(ui.signNow, key ? keyLabel(key) : '')
    }
  }
  // From outside this row, where the meter of the song is shown.
  function openMeter() {
    if (ui.meterMenu.hidden) return false
    ui.meterMenu.open = true
    ui.beats.focus()
    return true
  }
  return { draw, openMeter }
}
