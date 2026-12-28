import { midiOutputDevice } from './midi-output-device.mjs'
import { outputPlan, readOutput } from './midi-output-plan.mjs'
import { midiOutputView } from './midi-output-view.mjs'

const seconds = ms => (ms / 1000).toFixed(1) + '초'

export function openMidiOutput(host, { tracks, selection, perform, signal, current, closed }) {
  if (signal.aborted) throw new DOMException('닫힌 프로젝트입니다.', 'AbortError')
  const { dialog, ui, list, routes, assignments } = midiOutputView(tracks, selection?.label)
  const page = host.ownerDocument, win = page.defaultView
  let access, selected, source, preparation, playing, disposed = false
  const device = midiOutputDevice({
    changed({ elapsed, pass }) {
      if (!playing) return
      if (!current()) return stop('악보가 바뀌어 연주를 멈췄습니다.')
      ui.progress.value = elapsed
      ui.clock.textContent = pass + '회 · ' + seconds(elapsed) + ' / ' + seconds(ui.progress.max)
    },
    ended() { finish('연주를 마쳤습니다.') },
    failed(error) { finish(error.message, true) },
  })

  function status(message, error = false) {
    ui.status.textContent = message
    ui.status.classList.toggle('is-error', error)
  }
  function update() {
    ui.controls.disabled = !!playing
    ui.play.disabled = !source || !selected || !current()
    ui.play.hidden = !!playing
    ui.stop.hidden = !playing
  }
  function finish(message, error) {
    if (disposed) return
    const restoreFocus = page.activeElement === ui.stop
    playing = null
    status(message, error)
    describePort()
    if (restoreFocus && !ui.play.disabled) ui.play.focus()
  }
  function stop(message) {
    if (!playing) return
    finish(message)
    void device.stop()
  }
  function play() {
    if (disposed || playing || !current() || !source || page.hidden) return
    try {
      if (!selected || access.outputs.get(selected.id) !== selected || selected.state !== 'connected')
        throw new Error('연결된 MIDI 출력 기기를 선택하세요.')
      const plan = outputPlan(source, assignments(), ui.speed.valueAsNumber)
      playing = selected
      ui.progress.max = plan.duration
      ui.progress.value = 0
      status('연주 중')
      describePort()
      ui.stop.focus()
      void device.play(selected, plan, ui.loop.checked)
    } catch (error) { finish(error.message, true) }
  }

  async function prepare() {
    if (playing || disposed) return
    const ticket = preparation = {}
    const part = ui.part.value
    const excerpt = ui.scope.value === 'selection'
    source = null
    routes(null, part)
    ui.progress.value = 0
    ui.clock.textContent = ''
    status('연주 순서를 읽는 중입니다.')
    update()
    try {
      if (excerpt && !selection) throw new Error('연주할 마디나 박을 다시 선택하세요.')
      const result = await perform(part === '' ? undefined : Number(part))
      if (ticket !== preparation) return
      const ready = await readOutput(result.bytes, excerpt ? selection.ticks(result) : null)
      if (ticket !== preparation) return
      if (!current()) throw new Error('악보가 바뀌었습니다. 창을 다시 여세요.')
      routes(ready, part)
      source = ready
      status(ready.routes.length + '개 채널 · 원래 속도 ' + seconds(ready.duration))
      update()
    } catch (error) {
      if (ticket === preparation) status(error.message, true)
    }
  }

  function describePort() {
    ui.connection.textContent = selected ? ui.port.selectedOptions[0].textContent +
      (playing ? '' : ' · 연주를 누르면 연결합니다.') :
      ui.port.disabled ? '연결된 MIDI 출력 기기가 없습니다.' : '연주할 기기를 고르세요.'
    update()
  }
  function refreshPorts() {
    if (!access || disposed) return
    const outputs = [...access.outputs.values()].filter(output => output.state === 'connected')
    // A newly attached device can reuse an old id. Never resume on it.
    const removed = selected && !outputs.includes(selected)
    if (removed) {
      selected = null
      stop('출력 기기가 분리되어 연주를 멈췄습니다.')
    }
    list(outputs, selected)
    describePort()
    if (removed) ui.connection.textContent = '기기 연결이 끊겼습니다. 출력을 다시 고르세요.'
  }
  async function find() {
    if (disposed || playing || ui.find.disabled) return
    if (!win.navigator.requestMIDIAccess) {
      ui.connection.textContent = 'Web MIDI를 쓸 수 없습니다. 브라우저 지원과 HTTPS 연결을 확인하세요.'
      return
    }
    ui.find.disabled = true
    ui.connection.textContent = 'MIDI 접근 권한을 확인하고 있습니다.'
    access?.removeEventListener('statechange', refreshPorts)
    access = selected = null
    list([], null)
    update()
    try {
      const next = await win.navigator.requestMIDIAccess({ sysex: false })
      if (disposed) return
      access = next
      access.addEventListener('statechange', refreshPorts)
      refreshPorts()
    } catch (error) {
      if (!disposed) ui.connection.textContent = 'MIDI 출력 권한과 기기를 확인하세요. ' + error.message
    } finally { ui.find.disabled = false }
  }

  const hide = () => stop('창을 떠나 연주를 멈췄습니다.')
  const visibility = () => { if (page.hidden) hide() }
  function destroy() {
    if (disposed) return
    disposed = true
    preparation = playing = source = null
    signal.removeEventListener('abort', destroy)
    page.removeEventListener('visibilitychange', visibility)
    win.removeEventListener('pagehide', hide)
    access?.removeEventListener('statechange', refreshPorts)
    void device.destroy()
    dialog.onclose = null
    dialog.remove()
    closed()
  }
  ui.find.onclick = find
  ui.port.onchange = () => {
    selected = access?.outputs.get(ui.port.value)
    describePort()
  }
  ui.part.onchange = ui.scope.onchange = prepare
  ui.play.onclick = play
  ui.stop.onclick = () => stop('연주를 멈췄습니다.')
  ui.close.onclick = destroy
  dialog.oncancel = event => { event.preventDefault(); destroy() }
  dialog.onclose = destroy
  dialog.onkeydown = event => event.stopPropagation()
  signal.addEventListener('abort', destroy, { once: true })
  win.addEventListener('pagehide', hide)
  page.addEventListener('visibilitychange', visibility)
  host.append(dialog)
  try { dialog.showModal() } catch (error) { destroy(); throw error }
  void prepare()
  return { destroy }
}
