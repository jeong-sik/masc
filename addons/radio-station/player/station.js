const element = id => document.getElementById(id)
const set = (id, value) => { element(id).textContent = value }
const secret = location.hash.slice(1)
const headers = { Authorization: 'Bearer ' + secret }
const local = instant => instant.slice(11, 16)
const hhmm = show => local(show.local) + ' – ' + local(show.end)
const button = element('listen')
let rate
let playing
let context
let gain
let online = false
const lostConnection = '연결을 확인해 주세요. 서버가 다시 시작됐다면 새 청취 주소가 필요합니다.'

async function read(path, signal) {
  const response = await fetch(path, { headers, signal, cache: 'no-store' })
  if (!response.ok) throw new Error('방송국에서 새 청취 주소를 받아 주세요.')
  return response
}

function display(state) {
  const { edition, next, second, elapsed, duration, source } = state
  if (!online) set('problem', '')
  online = true
  rate = state.rate
  document.body.dataset.feed = source
  set('name', state.name)
  set('connection', '방송국 연결됨')
  set('clock', new Date(second * 1000).toLocaleTimeString('ko-KR', { hour12: false }))
  set('cue', state.label)
  set('badge', { show: '본방송', reserve: '예비 편성', memory: '비상 음원' }[source])
  set('show', source === 'show' ? edition.programme.title : '음악이 흐르는 시간')
  set('topic', source === 'show' ? edition.topic : '정규 방송을 준비하는 동안 예비 선곡을 들려드립니다.')
  set('people', source === 'show' ? 'DJ ' + edition.dj + '　·　패널 ' + edition.panel.join(', ') :
    edition ? '예정 프로그램　' + edition.programme.title : '방송 기록을 확인할 수 없습니다.')
  set('range', edition ? hhmm(edition) : '')
  if (edition) {
    element('progress').max = duration
    element('progress').value = elapsed
    set('start', local(edition.local))
    set('elapsed', Math.floor(elapsed / 60) + '분 경과')
    set('end', local(edition.end))
  }
  set('next', next?.programme.title || '편성 확인 중')
  set('nextTime', next ? hhmm(next) : '')
  set('nextHost', next ? 'DJ ' + next.dj : '')
  if (state.listener_backup) {
    set('connection', '방송국 재연결 중')
    set('badge', '청취기 예비곡')
    set('topic', '방송국 연결이 돌아올 때까지 이 컴퓨터에 미리 담아 둔 음악을 들려드립니다.')
    set('people', '예정 프로그램　' + edition.programme.title)
  }
  button.disabled = false
}

async function refresh() {
  try {
    const state = await (await read('/now')).json()
    if (state.rate) display(state)
  } catch {
    set('connection', '연결 끊김')
    online = false
    set('problem', lostConnection)
    button.disabled = !playing
  } finally {
    setTimeout(refresh, 1000)
  }
}

function stop() {
  playing?.abort()
  playing = null
  button.disabled = !online
  context?.close()
  context = gain = null
  document.body.classList.remove('playing')
  button.setAttribute('aria-label', '실시간 듣기')
  element('playIcon').setAttribute('d', 'M6 3l15 9L6 21z')
  set('mode', '실시간 듣기')
}

async function listen() {
  const session = new AbortController()
  playing = session
  try {
    set('problem', '')
    context = new AudioContext()
    gain = context.createGain()
    gain.connect(context.destination)
    gain.gain.value = element('level').valueAsNumber / 100
    await context.resume()
    if (playing !== session) return
    // A paused audio clock cannot consume a live feed. Rejoin at the live edge
    // on the next user gesture instead of accumulating scheduled buffers.
    context.onstatechange = () => {
      if (playing === session && context.state !== 'running') {
        stop()
        set('problem', '기기가 재생을 멈췄습니다. 실시간 듣기를 누르면 지금 방송에 다시 연결됩니다.')
      }
    }
    const response = await read('/stream', session.signal)
    const reader = response.body.getReader()
    const block = new Uint8Array(rate * 4)
    const view = new DataView(block.buffer)
    let used = 0
    let at = 0
    while (playing === session) {
      const { done, value } = await reader.read()
      if (done) throw new Error('stream closed')
      if (playing !== session) return
      let offset = 0
      while (offset < value.length) {
        const count = Math.min(value.length - offset, block.length - used)
        block.set(value.subarray(offset, offset + count), used)
        offset += count
        used += count
        if (used !== block.length) continue
        used = 0
        const audio = context.createBuffer(2, rate, rate)
        for (let ch = 0; ch < 2; ch++) {
          const samples = audio.getChannelData(ch)
          for (let i = 0; i < rate; i++) samples[i] = view.getInt16(4 * i + ch * 2, true) / 32768
        }
        if (context.state !== 'running') {
          stop()
          return
        }
        const cue = context.createBufferSource()
        cue.buffer = audio
        cue.connect(gain)
        if (at < context.currentTime || at === 0) at = context.currentTime + 1
        cue.start(at)
        at += audio.duration
        document.body.classList.add('playing')
        element('playIcon').setAttribute('d', 'M5 4h5v16H5zm9 0h5v16h-5z')
        button.setAttribute('aria-label', '청취 중지')
        set('mode', '듣는 중')
      }
    }
  } catch {
    if (playing !== session) return
    stop()
    set('problem', '재생이 끊겼습니다. 실시간 듣기를 다시 눌러 주세요.')
  }
}

button.addEventListener('click', () => playing ? stop() : listen())
element('level').addEventListener('input', event => {
  if (gain) gain.gain.value = event.target.valueAsNumber / 100
})
window.addEventListener('pagehide', stop)
if (secret) refresh()
else set('problem', '운영자 메뉴에서 station_listen으로 청취 주소를 받아 주세요.')
