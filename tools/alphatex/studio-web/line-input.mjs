import { lineGraph } from './line-input-audio.mjs'
import { linePanel } from './line-input-panel.mjs'

// Ask for the channels that Web Audio splitters must support. The actual
// stream may expose fewer, so the picker follows the granted settings.
const splitterChannels = 32
const constraints = device => ({
  audio: {
    ...(device && { deviceId: { exact: device } }),
    channelCount: { ideal: splitterChannels },
    autoGainControl: false, echoCancellation: false, noiseSuppression: false,
  },
  video: false,
})
const stopTracks = stream => stream.getTracks().forEach(track => track.stop())

function failure(error) {
  switch (error.name) {
    case 'NotAllowedError':
    case 'SecurityError': return '브라우저와 운영체제에서 마이크 권한을 허용한 뒤 연결하세요.'
    case 'NotFoundError':
    case 'OverconstrainedError': return '선택한 입력을 찾지 못했습니다. 장치 목록을 갱신하세요.'
    case 'NotReadableError': return '장치를 열 수 없습니다. 케이블이나 다른 앱의 사용 여부를 확인하세요.'
    default: return '라인 입력을 중단했습니다. ' + error.message
  }
}

export function lineInput(host, { signal, report }) {
  const panel = linePanel(host)
  const root = host.firstElementChild
  const { ui } = panel
  const media = navigator.mediaDevices
  const lifetime = new AbortController()
  const events = { signal: lifetime.signal }
  let session, listing
  const visible = () => !lifetime.signal.aborted && !document.hidden &&
    root.isConnected && !root.closest('[hidden],details:not([open])')
  const hidden = '입력 창이 닫혀 장치를 해제했습니다.'

  function message(text, error = false) {
    if (lifetime.signal.aborted) return
    ui.status.textContent = text
    ui.status.classList.toggle('is-error', error)
    if (error) report(text, true)
  }
  function cancelList() {
    listing = null
    ui.refresh.disabled = !media?.enumerateDevices
  }
  function pauseMeter(item) {
    if (item.frame !== undefined) cancelAnimationFrame(item.frame)
    item.frame = undefined
  }
  function stop(reason, error = false) {
    cancelList()
    const old = session
    session = null
    if (old) {
      old.controller.abort()
      pauseMeter(old)
      if (old.stream) stopTracks(old.stream)
      try { old.graph?.release() }
      finally {
        if (old.context && old.context.state !== 'closed') void old.context.close().catch(problem => {
          if (!session) message('오디오 장치를 닫지 못했습니다. ' + problem.message, true)
        })
      }
    }
    panel.display()
    message(reason, error)
  }
  function destroy() {
    if (lifetime.signal.aborted) return
    lifetime.abort()
    stop('')
    root.remove()
  }

  async function refresh(announce) {
    if (!visible() || !media?.enumerateDevices) return
    const request = listing = {}
    ui.refresh.disabled = true
    try {
      const devices = await media.enumerateDevices()
      if (request !== listing) return
      if (!panel.devices(devices)) stop('선택한 입력 장치가 사라졌습니다. 장치를 다시 고르세요.', true)
      else if (announce && !session) message('장치를 선택하고 입력 연결을 누르세요.')
    } catch (error) {
      if (request === listing) message('장치 목록을 읽지 못했습니다. ' + error.message, true)
    } finally {
      if (request === listing) cancelList()
    }
  }
  function meter(item) {
    if (item !== session || item.frozen) return
    if (!visible()) return stop(hidden)
    try {
      if (item.track.muted || item.context.state !== 'running') return sync(item)
      panel.meter(item.graph.read())
      const frame = requestAnimationFrame(() => { if (item.frame === frame) meter(item) })
      item.frame = frame
    } catch (error) { stop(failure(error), true) }
  }
  function monitor(item, on) {
    item.graph.monitor(on, Number(ui.volume.value))
    item.listening = on
  }
  function sync(item) {
    const { track, context, frozen } = item
    if (!visible()) return stop(hidden)
    if (context.state === 'closed') return stop('오디오 연결이 끊겼습니다. 다시 연결하세요.', true)
    const paused = context.state !== 'running', muted = track.muted
    if (paused || muted) monitor(item, false)
    panel.display({ connected: true, paused, muted, frozen, listening: item.listening })
    const name = track.label || '입력 장치'
    message(paused ? '오디오가 멈췄습니다. 오디오 재개를 누르세요.' : muted ? '장치에서 신호가 일시 중단됐습니다.' :
      name + ' · ' + (item.listening ? '모니터링 중' : '모니터링 꺼짐'))
    if (paused || muted || frozen) pauseMeter(item)
    else if (item.frame === undefined) meter(item)
  }
  function change(action) {
    const item = session
    if (!item?.graph) return
    try { action(item) }
    catch (error) { stop(failure(error), true) }
  }
  async function wake(item) {
    try {
      await item.context.resume()
      if (item === session && item.graph) sync(item)
    } catch (error) {
      if (item === session) stop(failure(error), true)
    }
  }

  // A GP tool tab can close while permission is pending or the meter
  // is frozen, when there are no frame callbacks to observe it.
  function watchPanel(item) {
    const watcher = new MutationObserver(() => {
      if (item === session && !visible()) stop(hidden)
    })
    item.controller.signal.addEventListener('abort', () => watcher.disconnect(), { once: true })
    for (let scope = host; scope; scope = scope.parentElement)
      watcher.observe(scope, { childList: true, attributes: true, attributeFilter: ['hidden', 'open'] })
  }

  async function connect() {
    if (session) return stop('입력을 해제했습니다.')
    if (!visible()) return
    cancelList()
    const device = ui.device.value
    const item = session = { controller: new AbortController(), listening: false, frozen: false }
    panel.display({ pending: true })
    message('브라우저에서 마이크 권한을 확인하세요.')
    try {
      watchPanel(item)
      // Start the audio clock during the click. Browser permission may
      // arrive after cancellation, a new connection or closing the project.
      const context = item.context = new AudioContext({ latencyHint: 'interactive' })
      if (context.state !== 'running') void wake(item)
      if (session !== item) return
      const stream = await media.getUserMedia(constraints(device))
      if (session !== item) return stopTracks(stream)
      item.stream = stream
      if (!visible()) return stop(hidden)
      const track = item.track = stream.getAudioTracks()[0]
      if (!track || track.readyState === 'ended') throw new Error('장치에서 오디오를 받지 못했습니다.')
      const { deviceId, channelCount } = track.getSettings()
      if (device && deviceId && device !== deviceId) throw new Error('다른 장치가 연결됐습니다. 입력을 다시 고르세요.')
      if (channelCount !== undefined && (!Number.isInteger(channelCount) || channelCount < 1))
        throw new Error('입력 채널 수를 확인할 수 없습니다.')
      const live = { signal: item.controller.signal }
      track.addEventListener('ended', () => {
        if (item === session) stop('입력 장치 연결이 끊겼습니다.', true)
      }, live)
      const update = () => { if (item === session) change(sync) }
      track.addEventListener('mute', update, live)
      track.addEventListener('unmute', update, live)
      context.addEventListener('statechange', update, live)
      item.graph = lineGraph(context, stream, channelCount)
      panel.channels(channelCount)
      item.graph.channel(0)
      item.graph.effects(panel.effects())
      sync(item)
      if (item === session) void refresh(false)
    } catch (error) {
      if (item === session) stop(failure(error), true)
    }
  }

  ui.refresh.onclick = () => refresh(true)
  ui.device.onchange = () => stop('새 장치를 사용하려면 입력을 연결하세요.')
  ui.connect.onclick = connect
  ui.resume.onclick = () => change(wake)
  ui.channel.onchange = () => change(item => {
    monitor(item, false)
    pauseMeter(item)
    item.frozen = false
    item.graph.channel(Number(ui.channel.value))
    sync(item)
  })
  ui.freeze.onclick = () => change(item => { item.frozen = !item.frozen; sync(item) })
  ui.monitor.onclick = () => change(item => {
    if (!visible()) return stop(hidden)
    if (item.context.state === 'running' && !item.track.muted) monitor(item, !item.listening)
    sync(item)
  })
  const effects = () => change(item => item.graph.effects(panel.effects()))
  ui.bypass.onchange = ui.limiter.onchange = effects
  for (const input of ui.controls.querySelectorAll('input[type=range]')) input.oninput = effects
  ui.volume.oninput = () => change(item => {
    panel.levels()
    if (item.listening) item.graph.volume(Number(ui.volume.value))
  })

  if (!media?.getUserMedia || !globalThis.AudioContext) {
    ui.connect.disabled = true
    message('라인 입력을 쓸 수 없습니다. HTTPS와 브라우저의 오디오 지원을 확인하세요.')
  }
  cancelList()
  media?.addEventListener?.('devicechange', () => {
    if (session) stop('오디오 장치가 바뀌어 입력을 끊었습니다. 장치를 확인한 뒤 다시 연결하세요.')
    void refresh(false)
  }, events)
  const hide = () => {
    if (session) stop('창이 숨겨져 입력을 끊었습니다.')
    else cancelList()
  }
  document.addEventListener('visibilitychange', () => { if (document.hidden) hide() }, events)
  window.addEventListener('pagehide', hide, events)
  if (signal.aborted) destroy()
  else signal.addEventListener('abort', destroy, events)
  return { destroy }
}
