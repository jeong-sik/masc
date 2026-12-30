// The buttons of a shared page that carries scripts (Server_shared_scripted_page).
// The page is in the still frame's srcdoc. Starting it replaces that frame with
// the one that runs scripts, which takes the page once through a port, as in
// dashboard/src/components/common/page-frame.ts.
{
  const FRAME_WAIT_MS = 20_000
  const button = document.querySelector('[data-frame]')
  const fill = document.querySelector('[data-fill]')
  const failure = document.querySelector('[role=alert]')
  const still = document.querySelector('iframe')
  let running = null

  const stop = () => {
    running.end()
    running.frame.replaceWith(still)
    running = null
    button.textContent = '움직이기'
    fill.hidden = true
  }
  const say = text => { failure.textContent = text; failure.hidden = false }
  const fail = () => { stop(); say('페이지를 움직이지 못했습니다. 다시 눌러 주세요.') }
  const start = () => {
    const frame = document.createElement('iframe')
    // randomUUID is missing on a plain http address.
    const id = Array.from(crypto.getRandomValues(new Uint8Array(18)), byte => byte.toString(16).padStart(2, '0')).join('')
    const receive = event => {
      if (event.source !== frame.contentWindow || event.origin !== 'null' ||
        event.data?.kind !== 'masc-page-frame-v1' || event.data.id !== id || event.ports.length !== 1) return
      end()
      const port = event.ports[0]
      try { port.postMessage(still.getAttribute('srcdoc')) }
      catch { fail() }
      finally { port.close() }
    }
    const timer = setTimeout(fail, FRAME_WAIT_MS)
    const end = () => { removeEventListener('message', receive); clearTimeout(timer) }
    addEventListener('message', receive)
    frame.title = still.title
    frame.sandbox = 'allow-scripts'
    frame.referrerPolicy = 'no-referrer'
    frame.src = `${button.dataset.frame}#${id}`
    still.replaceWith(frame)
    running = { frame, end }
    button.textContent = '멈추기'
    fill.hidden = !document.fullscreenEnabled
  }
  button.addEventListener('click', () => {
    failure.hidden = true
    if (running === null) start()
    else stop()
  })
  // This document asks for the screen, so the page itself is never allowed to.
  fill.addEventListener('click', () => {
    failure.hidden = true
    running.frame.focus()
    running.frame.requestFullscreen().catch(() => say('전체 화면을 열지 못했습니다.'))
  })
  button.hidden = false
}
