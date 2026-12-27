import { controls } from './gp-print-controls.mjs'
import { gpPrintLayout, gpPrintPage } from './gp-print-layout.mjs'
import { pagePreview } from './gp-print-preview.mjs'
import { printBook, savePage } from './score-print-page.mjs'

export function openGpPrint(host, source) {
  const { bridge, score, tree, closed } = source
  const controller = new AbortController()
  const { signal } = controller
  const dialog = document.createElement('dialog')
  dialog.className = 'ms-print-dialog ms-gp-print'
  dialog.setAttribute('aria-label', 'GP 기보 인쇄')
  dialog.setAttribute('aria-modal', 'true')
  const { ui, options: readOptions } = controls(dialog, source, arrange)
  const preview = pagePreview(ui, draw, invalid)
  let book, options, index = 0, anchor, busy = false, frame, printing
  function destroy() {
    if (signal.aborted) return
    controller.abort()
    bridge.signal.removeEventListener('abort', destroy)
    cancelAnimationFrame(frame)
    book = null
    preview.reset()
    dialog.onclose = null
    if (dialog.open) dialog.close()
    dialog.remove()
    closed()
  }
  function enable() {
    ui.settings.disabled = busy
    ui.view.disabled = ui.zoom.disabled = busy || !book
    ui.prev.disabled = busy || !book || index === 0
    ui.next.disabled = busy || !book || index >= book.pages.length - 1
    for (const button of [ui.print, ui.svg, ui.png]) button.disabled = busy || !book
  }
  function hint() {
    const notes = []
    if (options.tracks.some(i => options.profiles[i] === 'tab' &&
        score.tracks[i].staves.some(s => !s.isStringed || s.isPercussion)))
      notes.push('줄이 없는 악기와 타악기는 오선보로 표시합니다.')
    if (options.tracks.some(i => options.profiles[i] === 'numbered' && score.tracks[i].staves.some(s => s.isPercussion)))
      notes.push('타악기는 오선보로 표시합니다.')
    if (book.reduced) notes.push('용지를 넘는 단은 모든 파트를 함께 줄였습니다.')
    if (options.scales) notes.push(book.diagramCount
      ? 'Studio 음계도 ' + book.diagramCount + '개를 부록 ' + (book.pages.length - book.scorePages) + '쪽에 배치했습니다.'
      : '선택한 파트와 마디에 Studio 음계도가 없습니다.')
    return notes.join(' ')
  }
  function invalid(error) {
    book = null
    preview.reset()
    ui.number.value = ''
    ui.status.textContent = error.message
    enable()
  }
  function draw(page, keepAnchor = false) {
    if (!book || busy || page < 0 || page >= book.pages.length) return
    try {
      preview.show(book, options, page)
      index = page
      if (!keepAnchor) {
        const first = book.pages[page][0]
        anchor = page < book.scorePages ? { bar: first.first } : { bar: first.pos.bar + 1, diagram: first.key }
      }
      ui.number.value = (index + 1) + ' / ' + book.pages.length
      ui.status.textContent = hint()
      enable()
    } catch (error) { invalid(error) }
  }
  // A diagram and its source bar live on different pages. Retain the
  // diagram first, then its source if the appendix was removed.
  function restorePage() {
    if (!anchor) return draw(0)
    if (anchor.diagram) {
      const page = book.pages.findIndex((parts, i) =>
        i >= book.scorePages && parts.some(p => p.key === anchor.diagram))
      if (page >= 0) return draw(page, true)
    }
    const page = book.pages.findIndex((parts, i) =>
      i < book.scorePages && parts.some(p => anchor.bar >= p.first && anchor.bar <= p.last))
    draw(Math.max(page, 0), page >= 0 && !anchor.diagram)
  }
  function arrange() {
    if (busy || signal.aborted) return
    printing?.()
    printing = null
    book = null
    preview.reset()
    ui.number.value = ''
    enable()
    ui.status.textContent = '악보를 그리고 있습니다.'
    cancelAnimationFrame(frame)
    frame = requestAnimationFrame(() => {
      frame = undefined
      try {
        options = readOptions()
        book = gpPrintLayout(bridge.notationEngine, score, options, tree)
        restorePage()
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
  ui.view.onchange = () => draw(index, true)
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
    ui.preview.querySelector('[aria-current=page]')?.scrollIntoView?.({ block: 'nearest', inline: 'nearest' })
  }
  for (const format of ['svg', 'png', 'print']) ui[format].onclick = () => output(format)
  dialog.onkeydown = event => {
    event.stopPropagation()
    if ((event.ctrlKey || event.metaKey) && event.code === 'KeyP') {
      event.preventDefault()
      if (!event.repeat) void output('print')
    } else if (book && ui.preview.contains(event.target)) {
      const pages = { ArrowLeft: index - 1, ArrowRight: index + 1,
        PageUp: index - 1, PageDown: index + 1, Home: 0, End: book.pages.length - 1 }
      if (!Object.hasOwn(pages, event.key)) return
      event.preventDefault()
      draw(pages[event.key])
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
