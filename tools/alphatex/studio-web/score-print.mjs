import { printLayout, printPapers } from './score-print-layout.mjs'
import { printBook, printPage, savePage } from './score-print-page.mjs'

function controls(dialog) {
  dialog.innerHTML = `
    <header>
      <h2>악보 인쇄</h2>
      <button data-print="toggle" aria-pressed="false">인쇄 설정</button>
      <button data-print="close">닫기</button>
    </header>
    <div class="ms-print-content">
      <fieldset data-print="settings">
        <label>악보 제목<input data-print="title"></label>
        <label>작곡 · 편곡<input data-print="credit"></label>
        <label>출력 범위<select data-print="range">
          <option value="all">곡 전체</option>
          <option value="selected">선택한 마디</option>
        </select></label>
        <label>악보 형식<select data-print="profile">
          <option value="score-tab">오선보 + TAB</option>
          <option value="score">오선보</option>
          <option value="tab">TAB</option>
          <option value="numbered">숫자보</option>
          <option value="slash">리듬 슬래시</option>
        </select></label>
        <div class="ms-print-track-head"><strong>트랙</strong>
          <button data-print="current">현재 트랙</button><button data-print="all">전체</button>
        </div>
        <div class="ms-print-tracks" data-print="tracks"></div>
        <div class="ms-print-options">
          <label>용지<select data-print="paper"></select></label>
          <label>방향<select data-print="orientation">
            <option value="portrait">세로</option><option value="landscape">가로</option>
          </select></label>
          <label>여백 (mm)<input data-print="margin" type="number" min="0" step="any" value="12" required></label>
          <label>오선 높이 (mm)<select data-print="staff">
            <option value="5">5</option><option value="6">6</option><option value="7" selected>7</option>
            <option value="8">8</option><option value="10">10</option>
          </select></label>
        </div>
        <label>한 단의 최대 마디 수<input data-print="perLine" type="number" min="1" value="4" required></label>
        <div class="ms-print-marks">
          <label><input data-print="barNumbers" type="checkbox" checked>마디 번호</label>
          <label><input data-print="pageNumbers" type="checkbox" checked>쪽 번호</label>
        </div>
        <p data-print="performance" hidden>반복 구간을 연주 순서로 펼친 편집 악보입니다.</p>
      </fieldset>
      <div class="ms-print-browser">
        <div class="ms-print-nav">
          <button data-print="prev" aria-label="이전 쪽">‹</button>
          <output data-print="number"></output>
          <button data-print="next" aria-label="다음 쪽">›</button>
          <button data-print="zoom" aria-pressed="false">실제 크기</button>
        </div>
        <div class="ms-print-preview" data-print="preview" tabindex="0" aria-label="인쇄 미리보기"></div>
      </div>
    </div>
    <footer>
      <span role="status" data-print="status"></span>
      <div>
        <button data-print="svg" title="현재 쪽을 벡터 그림으로 다운로드">현재 쪽 SVG</button>
        <button data-print="png" title="현재 쪽을 그림으로 다운로드">현재 쪽 PNG</button>
        <button data-print="print" class="ms-primary">전체 쪽 인쇄 · PDF</button>
      </div>
    </footer>`
  for (const button of dialog.querySelectorAll('button')) button.type = 'button'
  return Object.fromEntries([...dialog.querySelectorAll('[data-print]')].map(el => [el.dataset.print, el]))
}

function fill(ui, source) {
  ui.title.value = source.song.title
  ui.performance.hidden = !source.song.bars?.length
  for (const name of printPapers.keys()) {
    const option = document.createElement('option')
    option.value = option.textContent = name
    ui.paper.append(option)
  }
  ui.profile.value = source.profile
  const choice = ui.range.options[1]
  choice.disabled = !source.range
  if (source.range) {
    const { firstBar, lastBar } = source.range
    choice.textContent = '선택한 마디 (' + firstBar + '–' + lastBar + ')'
  }
  return source.tracks.map((track, i) => {
    const item = document.createElement('label')
    const box = document.createElement('input')
    box.type = 'checkbox'
    box.checked = track.id === source.track.id
    item.append(box, (i + 1) + ' · ' + track.name)
    ui.tracks.append(item)
    return box
  })
}

function preview(dialog, source, fontUrl, signal, close) {
  const ui = controls(dialog)
  const boxes = fill(ui, source)
  let book, index = 0, printing, busy = false
  const headings = () => ({
    title: ui.title.value.trim(), credit: ui.credit.value.trim(),
    barNumbers: ui.barNumbers.checked, pageNumbers: ui.pageNumbers.checked,
  })
  function enable() {
    ui.settings.disabled = busy
    ui.prev.disabled = busy || !book || index === 0
    ui.next.disabled = busy || !book || index >= book.pages.length - 1
    for (const button of [ui.print, ui.svg, ui.png]) button.disabled = busy || !book
  }
  function draw(at) {
    if (!book) return
    index = Math.max(0, Math.min(at, book.pages.length - 1))
    ui.preview.replaceChildren(printPage(book, headings(), index))
    ui.preview.scrollTop = ui.preview.scrollLeft = 0
    ui.number.value = (index + 1) + ' / ' + book.pages.length
    ui.status.textContent = ''
    enable()
  }
  function arrange() {
    try {
      book = printLayout({ ...source, tracks: source.tracks.filter((_, i) => boxes[i].checked) }, {
        paper: ui.paper.value, orientation: ui.orientation.value, profile: ui.profile.value, scope: ui.range.value,
        staff: Number(ui.staff.value), margin: ui.margin.valueAsNumber, perLine: ui.perLine.valueAsNumber,
      })
      draw(0)
    } catch (error) {
      book = null
      ui.preview.replaceChildren()
      ui.number.value = ''
      ui.status.textContent = error.message
      enable()
    }
  }
  function chooseTracks(all) {
    boxes.forEach((box, i) => { box.checked = all || source.tracks[i].id === source.track.id })
    arrange()
  }
  async function output(format) {
    if (!book || busy) return
    busy = true
    enable()
    ui.status.textContent = '악보를 준비하고 있습니다.'
    try {
      printing?.()
      if (format === 'print') printing = await printBook(book, headings(), signal)
      else await savePage(book, headings(), index, format, fontUrl, signal)
      ui.status.textContent = ''
    } catch (error) {
      if (!signal.aborted) ui.status.textContent = error.message
    } finally {
      busy = false
      enable()
    }
  }
  dialog.onkeydown = event => {
    event.stopPropagation()
    if ((event.ctrlKey || event.metaKey) && event.code === 'KeyP') {
      event.preventDefault()
      void output('print')
    }
  }
  ui.settings.oninput = event => {
    if (event.target === ui.title || event.target === ui.credit) draw(index)
    else if (event.target.type === 'number') arrange()
  }
  ui.settings.onchange = event => {
    if (event.target === ui.barNumbers || event.target === ui.pageNumbers) draw(index)
    else if (event.target.type === 'checkbox' || event.target.tagName === 'SELECT') arrange()
  }
  ui.current.onclick = () => chooseTracks(false)
  ui.all.onclick = () => chooseTracks(true)
  ui.prev.onclick = () => draw(index - 1)
  ui.next.onclick = () => draw(index + 1)
  ui.toggle.onclick = () => {
    const controls = dialog.classList.toggle('show-settings')
    ui.toggle.setAttribute('aria-pressed', String(controls))
    ui.toggle.textContent = controls ? '미리보기' : '인쇄 설정'
  }
  ui.zoom.onclick = () => {
    const zoomed = ui.preview.classList.toggle('actual-size')
    ui.zoom.setAttribute('aria-pressed', String(zoomed))
    ui.zoom.textContent = zoomed ? '쪽 맞춤' : '실제 크기'
  }
  ui.close.onclick = close
  for (const name of ['svg', 'png', 'print']) ui[name].onclick = () => output(name)
  arrange()
}

// Take one immutable draft at opening time. Neither playback nor changing
// print options should move the range the musician chose.
export function mountScorePrint(host, getState, scoreFontUrl) {
  const open = document.createElement('button')
  open.type = 'button'
  open.textContent = '인쇄 · 내보내기'
  open.dataset.print = 'open'
  open.setAttribute('aria-haspopup', 'dialog')
  const failure = document.createElement('span')
  failure.setAttribute('role', 'status')
  host.append(open, failure)
  let dismiss
  open.onclick = () => {
    if (dismiss) return
    const dialog = document.createElement('dialog')
    const controller = new AbortController()
    dialog.className = 'ms-print-dialog'
    dialog.setAttribute('role', 'dialog')
    dialog.setAttribute('aria-modal', 'true')
    dialog.setAttribute('aria-label', '악보 인쇄')
    failure.textContent = ''
    function dispose() {
      dialog.onclose = null
      controller.abort()
      if (dialog.open) dialog.close()
      dialog.remove()
      dismiss = null
    }
    dismiss = dispose
    dialog.onclose = dispose
    // A close event is queued. Cancel pending downloads as soon as the
    // user closes the dialog, before a font or image promise can settle.
    dialog.oncancel = () => controller.abort()
    try {
      const state = getState()
      if (!state?.track) throw new Error('출력할 트랙을 고르세요.')
      preview(dialog, state, scoreFontUrl, controller.signal, dispose)
      host.append(dialog)
      dialog.showModal()
    } catch (error) {
      dismiss()
      failure.textContent = error.message
    }
  }
  return { destroy() {
    dismiss?.()
    open.remove()
    failure.remove()
  } }
}
