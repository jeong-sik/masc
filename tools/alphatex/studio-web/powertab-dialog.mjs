// Each answer belongs to one file. Closing a parent dialog or unmounting
// Studio must release a converter that is waiting for this particular bar.
export function choosePowerTabBar(host, { path, message, usedTicks, fullTicks }, { signal, stop }) {
  if (signal.aborted) return Promise.resolve(null)
  const dialog = host.ownerDocument.createElement('dialog')
  dialog.className = 'ms-ptb-dialog'
  dialog.dataset.ptb = 'firstBar'
  dialog.setAttribute('aria-label', 'PowerTab 첫 마디 길이')
  dialog.setAttribute('aria-modal', 'true')
  dialog.innerHTML = `
    <h2 tabindex="-1" autofocus>PowerTab 첫 마디 길이</h2>
    <bdi data-ptb="path"></bdi>
    <p data-ptb="message"></p>
    <p data-ptb="ticks"></p>
    <button type="button" data-ptb="pickup">
      <strong>못갖춘마디</strong><span>적힌 길이만큼만 연주합니다.</span>
    </button>
    <button type="button" data-ptb="full">
      <strong>온마디</strong><span>남은 길이만큼 끝에 쉼표를 넣습니다.</span>
    </button>
    <footer>
      <button type="button" data-ptb="stop" hidden>변환 모두 취소</button>
      <button type="button" data-ptb="cancel"></button>
    </footer>`
  const ui = Object.fromEntries([...dialog.querySelectorAll('[data-ptb]')].map(el => [el.dataset.ptb, el]))
  ui.path.textContent = path
  ui.message.textContent = message
  ui.ticks.textContent = '현재 ' + usedTicks + '틱 · 온마디 ' + fullTicks + '틱'
  ui.cancel.textContent = stop ? '이 파일 건너뛰기' : '열기 취소'
  ui.stop.hidden = !stop

  return new Promise((resolve, reject) => {
    let finished = false
    function finish(choice, error) {
      if (finished) return
      finished = true
      signal.removeEventListener('abort', dismiss)
      dialog.removeEventListener('cancel', cancel)
      dialog.removeEventListener('close', dismiss)
      dialog.onkeydown = null
      ui.pickup.onclick = ui.full.onclick = ui.cancel.onclick = ui.stop.onclick = null
      if (dialog.open) dialog.close()
      dialog.remove()
      if (error) reject(error)
      else resolve(choice)
    }
    function dismiss() { finish(null) }
    function cancel(event) {
      event.preventDefault()
      event.stopPropagation()
      dismiss()
    }
    ui.pickup.onclick = () => finish('pickup')
    ui.full.onclick = () => finish('full')
    ui.cancel.onclick = dismiss
    if (stop) ui.stop.onclick = stop
    dialog.onkeydown = event => event.stopPropagation()
    dialog.addEventListener('cancel', cancel)
    dialog.addEventListener('close', dismiss)
    signal.addEventListener('abort', dismiss, { once: true })
    try {
      host.append(dialog)
      dialog.showModal()
    } catch (error) { finish(null, error) }
  })
}
