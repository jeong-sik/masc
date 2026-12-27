import { gpPrintPage } from './gp-print-layout.mjs'

// A long score may contain many thousands of vector elements. Keep
// placeholders for every page. Paint the selected sheet and its immediate
// neighbors before the observer gets its first viewport notification.
export function pagePreview(ui, choose, fail) {
  const host = ui.preview
  const visible = new Set()
  let book, options, observer, buttons = [], index = -1
  function reset() {
    observer?.disconnect()
    visible.clear()
    observer = book = options = undefined
    buttons = []
    index = -1
    host.replaceChildren()
  }
  function paint(page) {
    const button = buttons[page]
    if (!button) return
    if (observer && !visible.has(page) && Math.abs(index - page) > 1) button.replaceChildren()
    else if (!button.firstElementChild) button.append(gpPrintPage(book, options, page))
  }
  function observe() {
    if (typeof IntersectionObserver !== 'function') {
      for (const page of buttons.keys()) paint(page)
      return
    }
    const watch = new IntersectionObserver(entries => {
      if (watch !== observer) return
      try {
        for (const entry of entries) {
          const page = Number(entry.target.dataset.sheet)
          if (entry.isIntersecting) visible.add(page)
          else visible.delete(page)
          paint(page)
        }
      } catch (error) { fail(error) }
    }, { root: host, rootMargin: '50%' })
    observer = watch
    for (const button of buttons) watch.observe(button)
  }
  function build() {
    host.style.setProperty('--gp-paper-ratio', String(book.width / book.height))
    host.style.setProperty('--gp-paper-width', book.widthMm + 'mm')
    buttons = book.pages.map((_, page) => {
      const button = document.createElement('button')
      button.type = 'button'
      button.tabIndex = -1
      button.dataset.sheet = String(page)
      button.setAttribute('aria-label', page + 1 + '쪽 선택' + (page >= book.scorePages ? ' · Studio 음계도' : ''))
      button.onclick = () => choose(page)
      button.ondblclick = () => {
        if (ui.view.disabled) return
        ui.view.value = 'page'
        choose(page)
        host.focus()
      }
      host.append(button)
      return button
    })
    observe()
  }
  function show(next, settings, page) {
    const focused = host.contains(document.activeElement) && document.activeElement !== host
    const mode = ui.view.value
    if (mode === 'page' || book !== next || host.dataset.view !== mode) {
      reset()
      book = next
      options = settings
      host.dataset.view = mode
      host.scrollTop = host.scrollLeft = 0
      if (mode === 'page') {
        host.append(gpPrintPage(book, options, page))
        return
      }
      build()
    }
    const previous = buttons[index]
    if (previous) {
      previous.removeAttribute('aria-current')
      previous.tabIndex = -1
    }
    const old = index
    index = page
    for (const i of [old - 1, old, old + 1, page - 1, page, page + 1]) paint(i)
    const button = buttons[page]
    button.tabIndex = 0
    button.setAttribute('aria-current', 'page')
    if (focused) button.focus({ preventScroll: true })
    button.scrollIntoView?.({ block: 'nearest', inline: 'nearest' })
  }
  return { show, reset }
}
