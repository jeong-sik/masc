import { playable } from '../studio-sheet.mjs'

const channels = 16
const systemReset = 0xff, controlChange = 0xb0, noteOn = 0x90, noteOff = 0x80
const allSoundOff = 120, allNotesOff = 123

function option(value, text) {
  const node = document.createElement('option')
  node.value = value
  node.textContent = text
  return node
}

// Zero groups notes until release. A positive interval groups nearby
// attacks even if a MIDI guitar sends the releases considerably later.
function midiChords({ strike, insert, report }) {
  const held = new Map()
  let notes = [], timer, last, problem
  function reset() {
    clearTimeout(timer)
    last = undefined
    notes = []
    problem = null
    held.clear()
  }
  function finish() {
    const chord = notes, error = problem
    reset()
    if (error) report(error)
    else if (chord.length) insert(chord)
  }
  function packet(data, time, { channel, interval, strings, reverse }) {
    const [status, pitch, velocity] = data
    const kind = status & 0xf0, source = (status & 15) + 1
    const index = source - channel
    if (status !== systemReset && (strings ? index < 0 || index >= strings.tuning.length : channel && source !== channel)) return
    if (status === systemReset || (kind === controlChange && (pitch === allSoundOff || pitch === allNotesOff))) {
      reset()
      report('MIDI 리셋으로 입력 중인 음을 취소했습니다.')
      return
    }
    if (kind !== noteOn && kind !== noteOff) return
    if (data.length !== 3 || pitch > 127 || velocity > 127) {
      reset()
      report('잘못된 MIDI 음표를 받았습니다.')
      return
    }
    const key = source * 128 + pitch
    if (kind === noteOff || velocity === 0) {
      if (!held.has(key)) return
      const left = held.get(key) - 1
      if (left) held.set(key, left)
      else held.delete(key)
      if (!held.size) finish()
      return
    }
    if (interval && last !== undefined && time - last > interval) finish()
    const string = strings && (reverse ? strings.tuning.length - index : index + 1)
    const note = { pitch, velocity, ...(string && { string }) }
    if (!strike(note)) return reset()
    if (interval) {
      clearTimeout(timer)
      last = time
      timer = setTimeout(finish, interval)
    } else held.set(key, (held.get(key) ?? 0) + 1)
    if (problem) return report(problem)
    if (string && !playable(strings, string, pitch)) {
      problem = string + '번 줄에서 낼 수 없는 음입니다. 이 화음은 넣지 않습니다.'
    } else if (notes.some(n => n.pitch === pitch)) {
      problem = '한 화음에 같은 높이의 음이 겹쳐 넣을 수 없습니다.'
    } else notes.push(note)
    if (problem) report(problem)
  }
  return { packet, reset }
}

export function midiDevice(host, actions) {
  host.innerHTML = `<button type="button" data-midi="find">MIDI 기기 찾기</button>
    <label hidden>입력 기기<select data-midi="port"></select></label>
    <label hidden>채널<select data-midi="route"></select></label>
    <label hidden>시작 채널<select data-midi="first"></select></label>
    <label hidden title="0이면 모든 건반을 뗄 때 한 화음을 넣습니다.">화음 간격
      <input type="number" value="0" min="0" max="1000" step="1" data-midi="interval">ms</label>
    <span role="status" data-midi="status"></span>`
  const { find, port, route, first, interval, status } = Object.fromEntries(
    [...host.querySelectorAll('[data-midi]')].map(el => [el.dataset.midi, el]))
  const chords = midiChords(actions)
  let owner, selected, instrument
  const mapped = () => route.value === 'high' || route.value === 'low'
  const options = n => Array.from({ length: n }, (_, i) => option(i + 1, String(i + 1)))
  function showRoute() {
    first.parentElement.hidden = route.parentElement.hidden || !mapped()
    if (route.parentElement.hidden) return
    route.setAttribute('aria-invalid', String(!route.value))
    status.textContent = !route.value ? '이 보표에서는 이전 줄 배정을 쓸 수 없습니다. MIDI 채널을 다시 고르세요.'
      : '0 ms는 건반을 모두 놓을 때 입력합니다.'
  }
  function configure(next) {
    const count = next?.tuning.length
    if (!route.options.length || count !== instrument?.tuning.length) {
      // Rebuilding the string options must never widen a channel filter.
      const previous = !route.options.length ? '0' : mapped() ? '' : route.value
      const start = first.value
      chords.reset()
      route.replaceChildren(option(0, '전체'), ...options(channels))
      first.replaceChildren()
      if (count && count <= channels) {
        route.append(option('high', '기타 · 1번 줄부터'), option('low', '기타 · ' + count + '번 줄부터'))
        first.replaceChildren(...options(channels - count + 1))
        if (start && Number(start) + count - 1 <= channels) first.value = start
      }
      route.value = previous
      if (!route.value) {
        const choose = option('', '채널 선택')
        choose.disabled = true
        route.prepend(choose)
        route.value = ''
      }
      showRoute()
    }
    instrument = next
  }
  function cancel() {
    chords.reset()
    actions.clear()
    first.parentElement.hidden = !selected || !mapped()
  }
  route.onchange = () => { cancel(); showRoute() }
  first.onchange = interval.oninput = cancel
  function receive(event) {
    if (event.currentTarget !== selected?.input || !actions.active()) return
    if (!route.value || mapped() && !first.value) return
    if (!interval.checkValidity() || !interval.value) {
      actions.report('화음 간격을 0–1000 ms로 입력하세요. 0이면 건반을 놓을 때 입력합니다.')
      return
    }
    chords.packet(event.data, event.timeStamp, {
      channel: Number(mapped() ? first.value : route.value),
      strings: mapped() ? instrument : null, reverse: route.value === 'low',
      interval: Number(interval.value),
    })
  }
  async function release(input) {
    try { await input.close() }
    catch (error) { actions.report('MIDI 포트를 닫지 못했습니다. ' + error.message) }
  }
  function detach() {
    const old = selected
    selected = null
    cancel()
    route.parentElement.hidden = interval.parentElement.hidden = true
    if (!old) return
    old.input.removeEventListener('midimessage', receive)
    void release(old.input)
  }
  port.onchange = async () => {
    detach()
    const input = owner?.access?.inputs.get(port.value)
    status.textContent = ''
    if (!input) return
    const choice = selected = { input }
    status.textContent = '기기 연결 중'
    try {
      await input.open()
      if (choice !== selected) {
        if (selected?.input !== input && input.connection === 'open') await release(input)
        return
      }
      if (input.state !== 'connected') throw new Error('기기 연결이 끊겼습니다.')
      input.addEventListener('midimessage', receive)
      route.parentElement.hidden = interval.parentElement.hidden = false
      showRoute()
    } catch (error) {
      if (selected !== choice) return
      detach()
      port.value = ''
      status.textContent = 'MIDI 기기를 열 수 없습니다. ' + error.message
    }
  }
  function list() {
    const { inputs } = owner.access
    const devices = [...inputs.values()].filter(input => input.state === 'connected')
    port.replaceChildren(option('', '선택 안 함'), ...devices.map(input => option(input.id, input.name || input.id)))
    if (selected && !devices.includes(selected.input)) {
      detach()
      status.textContent = '입력 기기 연결이 끊겼습니다.'
    } else if (!selected) status.textContent = devices.length ? '입력 기기를 고르세요.' : '연결된 MIDI 입력 기기가 없습니다.'
    port.value = selected?.input.id ?? ''
    port.parentElement.hidden = !devices.length
  }
  function stop() {
    owner?.access?.removeEventListener('statechange', list)
    owner = null
    detach()
    port.replaceChildren()
    port.parentElement.hidden = true
    status.textContent = ''
    find.textContent = 'MIDI 기기 찾기'
  }
  find.onclick = async () => {
    if (owner) return stop()
    if (!actions.active()) return
    if (!navigator.requestMIDIAccess) {
      status.textContent = '이 환경에서 Web MIDI를 쓸 수 없습니다. HTTPS와 브라우저 지원을 확인하세요.'
      return
    }
    const request = owner = { access: null }
    find.textContent = 'MIDI 취소'
    status.textContent = 'MIDI 권한 확인 중'
    try {
      const access = await navigator.requestMIDIAccess({ sysex: false })
      if (owner !== request) return
      request.access = access
      access.addEventListener('statechange', list)
      find.textContent = 'MIDI 해제'
      list()
    } catch (error) {
      if (owner !== request) return
      stop()
      status.textContent = 'MIDI 접근 권한을 확인하세요. ' + error.message
    }
  }
  return { configure, cancel: chords.reset, stop }
}
