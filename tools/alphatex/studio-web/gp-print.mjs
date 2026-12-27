import { gpPrintLayout, gpPrintPage } from './gp-print-layout.mjs'
import { fillPaperSizes, printBook, savePage } from './score-print-page.mjs'

function controls(dialog, { score, track, profile = 'source', title, selection }) {
  dialog.innerHTML = `
    <header>
      <h2>GP 기보 인쇄</h2>
      <button data-gp-print="toggle" aria-pressed="false">인쇄 설정</button>
      <button data-gp-print="close">닫기</button>
    </header>
    <div class="ms-print-content">
      <fieldset data-gp-print="settings">
        <label>악보 제목<input data-gp-print="title"></label>
        <div class="ms-print-track-head">
          <strong>트랙</strong>
          <button data-gp-print="current">현재 파트</button>
          <button data-gp-print="all">총보</button>
        </div>
        <div class="ms-print-tracks" data-gp-print="tracks"></div>
        <label>보표<select data-gp-print="profile">
          <option value="source">악보에 저장된 표기</option>
          <option value="score-tab">오선보 + TAB</option>
          <option value="score">오선보</option>
          <option value="tab">TAB</option>
        </select></label>
        <div class="ms-print-options">
          <label>시작 마디<input data-gp-print="first" type="number" min="1" value="1" required></label>
          <label>끝 마디<input data-gp-print="last" type="number" min="1" required></label>
        </div>
        <p>도돌이표를 펼치지 않은 원래 마디 번호로 고르세요.</p>
        <div class="ms-print-options">
          <label>용지<select data-gp-print="paper"></select></label>
          <label>방향<select data-gp-print="orientation">
            <option value="portrait">세로</option><option value="landscape">가로</option>
          </select></label>
          <label>여백 (mm)<input data-gp-print="margin" type="number" min="0" step="any" value="12" required></label>
          <label>오선 높이 (mm)<select data-gp-print="staff">
            <option>5</option><option>6</option><option selected>7</option><option>8</option><option>10</option>
          </select></label>
        </div>
        <label>줄바꿈<select data-gp-print="layout">
          <option value="auto">용지에 맞춤</option><option value="source">악보에 저장된 단 구성</option>
          <option value="1">한 단에 1마디</option><option value="2">한 단에 2마디</option>
          <option value="3">한 단에 3마디</option><option value="4">한 단에 4마디</option>
          <option value="6">한 단에 6마디</option><option value="8">한 단에 8마디</option>
        </select></label>
        <div class="ms-print-marks">
          <label><input data-gp-print="barNumbers" type="checkbox" checked>마디 번호</label>
          <label><input data-gp-print="pageNumbers" type="checkbox" checked>쪽 번호</label>
        </div>
      </fieldset>
      <div class="ms-print-browser">
        <div class="ms-print-nav">
          <button data-gp-print="prev" aria-label="이전 쪽">‹</button>
          <output data-gp-print="number"></output>
          <button data-gp-print="next" aria-label="다음 쪽">›</button>
          <button data-gp-print="zoom" aria-pressed="false">실제 크기</button>
        </div>
        <div data-gp-print="preview" class="ms-print-preview" role="region" tabindex="0" aria-label="GP 인쇄 미리보기"></div>
      </div>
    </div>
    <footer>
      <span role="status" data-gp-print="status"></span>
      <div>
        <button data-gp-print="svg">현재 쪽 SVG</button>
        <button data-gp-print="png">현재 쪽 PNG</button>
        <button data-gp-print="print" class="ms-primary">전체 쪽 인쇄 · PDF</button>
      </div>
    </footer>`
  for (const button of dialog.querySelectorAll('button')) button.type = 'button'
  const ui = Object.fromEntries([...dialog.querySelectorAll('[data-gp-print]')].map(el => [el.dataset.gpPrint, el]))
  ui.title.value = score.title || title || ''
  // ScoreTab in the GP editor follows the file's staff flags. Forcing
  // both staves on would replace a saved slash or numbers-only part.
  ui.profile.value = profile === 'score-tab' ? 'source' : profile
  ui.first.max = ui.last.max = ui.last.value = String(score.masterBars.length)
  if (selection) {
    ui.first.value = String(selection.first + 1)
    ui.last.value = String(selection.last + 1)
  }
  fillPaperSizes(ui.paper)
  const boxes = score.tracks.map((part, i) => {
    const label = document.createElement('label')
    const box = document.createElement('input')
    box.type = 'checkbox'
    box.checked = track === i
    label.append(box, (i + 1) + ' · ' + part.name)
    ui.tracks.append(label)
    return box
  })
  return { ui, boxes }
}

export function openGpPrint(host, source) {
  const { bridge, score, track, closed } = source
  const controller = new AbortController()
  const { signal } = controller
  const dialog = document.createElement('dialog')
  dialog.className = 'ms-print-dialog ms-gp-print'
  dialog.setAttribute('aria-label', 'GP 기보 인쇄')
  dialog.setAttribute('aria-modal', 'true')
  const { ui, boxes } = controls(dialog, source)
  let book, options, index = 0, busy = false, frame, printing
  function destroy() {
    if (signal.aborted) return
    controller.abort()
    bridge.signal.removeEventListener('abort', destroy)
    cancelAnimationFrame(frame)
    book = null
    ui.preview.replaceChildren()
    dialog.onclose = null
    if (dialog.open) dialog.close()
    dialog.remove()
    closed()
  }
  function enable() {
    ui.settings.disabled = busy
    ui.prev.disabled = busy || !book || index === 0
    ui.next.disabled = busy || !book || index >= book.pages.length - 1
    for (const button of [ui.print, ui.svg, ui.png]) button.disabled = busy || !book
  }
  function hint() {
    const notes = []
    if (options.profile === 'tab' && options.tracks.some(i => score.tracks[i].staves.some(s => !s.isStringed || s.isPercussion)))
      notes.push('줄이 없는 악기와 타악기는 오선보로 표시합니다.')
    if (book.reduced) notes.push('용지를 넘는 단은 모든 파트를 함께 줄였습니다.')
    return notes.join(' ')
  }
  function invalid(error) {
    book = null
    ui.preview.replaceChildren()
    ui.number.value = ''
    ui.status.textContent = error.message
    enable()
  }
  function draw(page) {
    if (!book || busy || page < 0 || page >= book.pages.length) return
    try {
      ui.preview.replaceChildren(gpPrintPage(book, options, page))
      ui.preview.scrollTop = ui.preview.scrollLeft = 0
      index = page
      ui.number.value = (index + 1) + ' / ' + book.pages.length
      ui.status.textContent = hint()
      enable()
    } catch (error) { invalid(error) }
  }
  function arrange() {
    if (busy || signal.aborted) return
    printing?.()
    printing = null
    book = null
    enable()
    ui.status.textContent = '악보를 그리고 있습니다.'
    cancelAnimationFrame(frame)
    frame = requestAnimationFrame(() => {
      frame = undefined
      const tracks = boxes.flatMap((box, i) => box.checked ? [i] : [])
      options = {
        title: ui.title.value.trim(), profile: ui.profile.value, tracks,
        names: tracks.map(i => score.tracks[i].name || '트랙 ' + (i + 1)),
        first: ui.first.valueAsNumber, last: ui.last.valueAsNumber, staff: Number(ui.staff.value),
        paper: ui.paper.value, orientation: ui.orientation.value, margin: ui.margin.valueAsNumber,
        layout: ui.layout.value, barNumbers: ui.barNumbers.checked, pageNumbers: ui.pageNumbers.checked,
      }
      try {
        book = gpPrintLayout(bridge.notationEngine, score, options)
        draw(0)
      } catch (error) { invalid(error) }
    })
  }
  async function output(format) {
    if (!book || busy || signal.aborted) return
    busy = true
    enable()
    ui.status.textContent = '출력할 악보를 준비하고 있습니다.'
    try {
      printing?.()
      if (format === 'print') printing = await printBook(book, options, signal, gpPrintPage)
      else await savePage(book, options, index, format, bridge.scoreFontUrl, signal, gpPrintPage)
      if (!signal.aborted) ui.status.textContent = hint()
    } catch (error) {
      if (!signal.aborted) ui.status.textContent = error.message
    } finally {
      busy = false
      if (!signal.aborted) enable()
    }
  }
  function chooseTracks(all) {
    boxes.forEach((box, i) => { box.checked = all || i === track })
    arrange()
  }
  ui.current.onclick = () => chooseTracks(false)
  ui.all.onclick = () => chooseTracks(true)
  ui.settings.oninput = event => {
    if (event.target === ui.title || event.target.type === 'number') arrange()
  }
  ui.settings.onchange = event => {
    if (event.target.type === 'checkbox' || event.target.tagName === 'SELECT') arrange()
  }
  ui.prev.onclick = () => draw(index - 1)
  ui.next.onclick = () => draw(index + 1)
  ui.toggle.onclick = () => {
    const settings = dialog.classList.toggle('show-settings')
    ui.toggle.setAttribute('aria-pressed', String(settings))
    ui.toggle.textContent = settings ? '미리보기' : '인쇄 설정'
  }
  ui.zoom.onclick = () => {
    const zoom = ui.preview.classList.toggle('actual-size')
    ui.zoom.setAttribute('aria-pressed', String(zoom))
    ui.zoom.textContent = zoom ? '쪽 맞춤' : '실제 크기'
  }
  for (const format of ['svg', 'png', 'print']) ui[format].onclick = () => output(format)
  dialog.onkeydown = event => {
    event.stopPropagation()
    if ((event.ctrlKey || event.metaKey) && event.code === 'KeyP') {
      event.preventDefault()
      if (!event.repeat) void output('print')
    } else if (event.target === ui.preview && ['ArrowLeft', 'ArrowRight'].includes(event.key)) {
      event.preventDefault()
      draw(index + (event.key === 'ArrowLeft' ? -1 : 1))
    }
  }
  ui.close.onclick = destroy
  dialog.oncancel = event => { event.preventDefault(); destroy() }
  dialog.onclose = destroy
  bridge.signal.throwIfAborted()
  bridge.signal.addEventListener('abort', destroy)
  try {
    host.append(dialog)
    dialog.showModal()
    arrange()
  } catch (error) { destroy(); throw error }
  return { destroy }
}
