const element = id => document.getElementById(id)
const set = (id, value) => { element(id).textContent = value }
const secret = location.hash.slice(1)
const headers = { Authorization: 'Bearer ' + secret }
const local = instant => instant.slice(11, 16)
const hhmm = show => local(show.local) + ' – ' + local(show.end)
const button = element('listen')
let rate
let displayedSecond = null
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

function clockPaused() {
  online = false
  set('connection', '시각 보정 대기')
  set('badge', '송출 대기')
  set('problem', '시스템 시계가 뒤로 갔습니다. 마지막 송출 시각을 지나면 방송이 다시 나옵니다.')
  set('cue', '—')
  set('mode', playing ? '송출 대기 중' : '실시간 듣기')
  document.body.classList.remove('playing')
  button.disabled = !playing
}

function display(state) {
  const { edition, next, second, elapsed, duration, source } = state
  if (!online) set('problem', '')
  online = true
  rate = state.rate
  displayedSecond = second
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
    // During playback the label belongs to the audible frame. A poll started
    // before the click can still finish after listening begins.
    if (playing) return
    const state = await (await read('/now')).json()
    if (playing) return
    if (state.resume_at != null || state.second > Math.floor(Date.now() / 1000)) clockPaused()
    else if (state.rate) display(state)
  } catch {
    if (playing) return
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

// Dial sends one JSON line and one second of stereo s16le per frame.
// Neither the newline nor a sample has to align with a network chunk.
async function* frames(response, sampleRate) {
  if (response.headers.get('Content-Type') !== 'application/vnd.masc.radio-frames.v1') {
    throw new Error('incompatible stream')
  }
  const reader = response.body.getReader()
  const decoder = new TextDecoder('utf-8', { fatal: true })
  const block = new Uint8Array(sampleRate * 4)
  const pcm = new DataView(block.buffer)
  let header = ''
  let state = null
  let previous = null
  let used = 0
  while (true) {
    const { done, value } = await reader.read()
    if (done) throw new Error('stream closed')
    let offset = 0
    while (offset < value.length) {
      if (!state) {
        const end = value.indexOf(10, offset)
        if (end < 0) {
          header += decoder.decode(value.subarray(offset), { stream: true })
          break
        }
        state = JSON.parse(header + decoder.decode(value.subarray(offset, end)))
        if (state?.rate !== sampleRate || !Number.isSafeInteger(state.second)
          || (previous !== null && state.second <= previous)) throw new Error('invalid station frame')
        previous = state.second
        header = ''
        offset = end + 1
      }
      const count = Math.min(value.length - offset, block.length - used)
      block.set(value.subarray(offset, offset + count), used)
      offset += count
      used += count
      if (used === block.length) {
        yield { state, pcm }
        state = null
        used = 0
      }
    }
  }
}

// Both the station and the optional local receiver use this computer's clock.
// The receiver emits the preceding second. Allow that one-second relay delay
// plus the player's one-second buffer on both paths.
const playbackDelay = 2

function schedule(session, queued, state, pcm, at) {
  const start = Math.max(at, context.currentTime)
  const offset = start - at
  if (offset >= 1) return
  const audio = context.createBuffer(2, state.rate, state.rate)
  for (let ch = 0; ch < 2; ch++) {
    const samples = audio.getChannelData(ch)
    for (let i = 0; i < state.rate; i++) samples[i] = pcm.getInt16(4 * i + ch * 2, true) / 32768
  }
  const cue = context.createBufferSource()
  cue.buffer = audio
  cue.connect(gain)
  queued.add(cue)
  cue.onended = () => queued.delete(cue)
  cue.start(start, offset)
  const show = () => {
    if (playing !== session || !queued.has(cue)) return
    const until = at - context.currentTime
    if (until > 0) return setTimeout(show, Math.ceil(until * 1000))
    if (until <= -audio.duration) return
    display(state)
    document.body.classList.add('playing')
    set('mode', '듣는 중')
  }
  show()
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
    let origin = Date.now() / 1000 - context.currentTime
    const queued = new Set()
    let latest = displayedSecond
    function syncClock() {
      const wall = Date.now() / 1000
      const clock = wall - context.currentTime
      // The first packet on a new connection can be the last buffered
      // second before a rollback. Never reserve it for a future play.
      const waiting = latest !== null && latest > Math.floor(wall)
      if (waiting || Math.abs(clock - origin) >= 1) {
        for (const cue of queued) cue.stop()
        queued.clear()
        origin = clock
      }
      if (waiting) clockPaused()
      return !waiting
    }
    // The transmitter sends no packets while the clock catches up.
    function watchClock() {
      if (playing !== session) return
      syncClock()
      setTimeout(watchClock, 1000)
    }
    watchClock()
    const response = await read('/frames', session.signal)
    if (playing !== session) return
    element('playIcon').setAttribute('d', 'M5 4h5v16H5zm9 0h5v16h-5z')
    button.setAttribute('aria-label', '청취 중지')
    set('mode', '방송 연결 중')
    for await (const { state, pcm } of frames(response, rate)) {
      if (playing !== session) return
      if (context.state !== 'running') {
        stop()
        return
      }
      latest = state.second
      if (syncClock()) schedule(session, queued, state, pcm, state.second + playbackDelay - origin)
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
