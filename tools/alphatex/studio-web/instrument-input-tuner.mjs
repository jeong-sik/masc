import { pitchName } from './piano-roll.mjs'
import { writeLabel } from './studio-labels.mjs'

const semitones = 12, cents = 100, concertA = 69
const minHz = 25, maxHz = 1500
const quietPower = 0.001 ** 2, periodicityThreshold = 0.12
const analysisRate = 12_000
const spectrumSize = 32768, quietBinDb = -70
const frameMilliseconds = 80
const halfStep = cents / 2, inTune = 5
const frequency = (pitch, reference) => reference * 2 ** ((pitch - concertA) / semitones)
function detune(hz, target) {
  const value = Math.round(cents * semitones * Math.log2(hz / target))
  return value === 0 ? 0 : value
}
const offset = (left, center, right) => {
  const curvature = left + right - 2 * center
  return Number.isFinite(curvature) && curvature ? (left - right) / (2 * curvature) : 0
}

// Use the most recent two bass periods of the analyser window. A short
// moving average before decimation keeps the lag search off the audio path.
export function fundamental(samples, rate) {
  const stride = Math.max(1, Math.floor(rate / analysisRate))
  const effective = rate / stride
  const horizon = Math.ceil(effective / minHz) + 1
  const start = samples.length - 2 * horizon * stride
  if (start < 0) return null
  const signal = new Float64Array(horizon * 2)
  let sum = 0, energy = 0
  for (let i = 0, at = start; i < signal.length; i++) {
    let sample = 0
    for (let j = 0; j < stride; j++) sample += samples[at++]
    const value = signal[i] = sample / stride
    sum += value
    energy += value ** 2
  }
  if (energy / signal.length - (sum / signal.length) ** 2 < quietPower) return null

  // First pronounced minimum of YIN's cumulative mean normalized difference.
  const minimum = Math.floor(effective / maxHz)
  let cumulative = 0, left = 1, center = 1
  for (let lag = 1; lag <= horizon; lag++) {
    let difference = 0
    for (let i = 0; i < horizon; i++) difference += (signal[i] - signal[i + lag]) ** 2
    cumulative += difference
    const right = cumulative ? difference * lag / cumulative : 1
    if (lag > minimum && center < periodicityThreshold && center <= left && center < right) {
      const hz = effective / (lag - 1 + offset(left, center, right))
      return hz >= minHz && hz <= maxHz ? hz : null
    }
    left = center
    center = right
  }
  return null
}

// Read a local spectral peak only within half a semitone of an open
// string. A harmonic at the same frequency cannot identify a string.
export function stringCents(bins, binHz, pitch, reference) {
  const start = Math.max(1, Math.round(frequency(pitch - 0.5, reference) / binHz))
  const end = Math.min(bins.length - 2, Math.round(frequency(pitch + 0.5, reference) / binHz))
  let strongest = quietBinDb, result = null
  for (let k = start; k <= end; k++) {
    const db = bins[k]
    if (!(db > strongest && db > bins[k - 1] && db >= bins[k + 1])) continue
    const peak = (k + offset(bins[k - 1], db, bins[k + 1])) * binHz
    const deviation = detune(peak, frequency(pitch, reference))
    if (Math.abs(deviation) <= halfStep) {
      result = deviation
      strongest = db
    }
  }
  return result
}

function display(reading, bar, delta, name) {
  writeLabel(reading, delta === null ? '—' : name + (delta > 0 ? '+' : '') + delta + ' ¢')
  bar.hidden = delta === null
  if (delta === null) {
    delete reading.dataset.tuned
    return
  }
  bar.value = delta
  reading.dataset.tuned = String(Math.abs(delta) <= inTune)
}

function meter(name) {
  const bar = document.createElement('meter')
  Object.assign(bar, { min: -halfStep, max: halfStep, low: -inTune, high: inTune, optimum: 0, hidden: true })
  bar.setAttribute('aria-label', name + ' 편차 (센트)')
  return bar
}

export function microphoneTuner(host, active) {
  host.innerHTML = `<div class="ms-in-row">
      <button type="button" data-tuner="mic">마이크 튜너 켜기</button>
      <label>A4 <input type="number" data-tuner="reference" min="400" max="480" value="440" step="0.1"> Hz</label>
      <span data-tuner="reading"></span>
      <span data-tuner="status" role="status"></span>
    </div>
    <div class="ms-in-strings" data-tuner="strings" hidden></div>
    <p data-tuner="hint" hidden>한 줄을 눌러 기준음을 고정하세요. 배음이 겹치면 한 줄씩 확인하세요.</p>`
  const { mic, reference, reading, status, strings, hint } = Object.fromEntries(
    [...host.querySelectorAll('[data-tuner]')].map(el => [el.dataset.tuner, el]))
  const main = meter('단음')
  reading.after(main)
  let session, locked, rows = []
  function configure(instrument) {
    const tuning = instrument?.tuning ?? []
    if (rows.length === tuning.length && rows.every(row => tuning[row.index] === row.pitch)) return
    locked = null
    rows = tuning.map((pitch, index) => {
      const name = (index + 1) + '번 ' + pitchName(pitch)
      const button = document.createElement('button')
      const value = document.createElement('span'), bar = meter(name)
      button.type = 'button'
      button.setAttribute('aria-pressed', 'false')
      button.append(name, value, bar)
      button.onclick = () => {
        locked = index === locked ? null : index
        for (const row of rows) row.button.setAttribute('aria-pressed', String(row.index === locked))
      }
      return { pitch, index, button, value, bar }
    }).sort((a, b) => a.pitch - b.pitch)
    strings.replaceChildren(...rows.map(r => r.button))
    strings.hidden = hint.hidden = !session?.analyser || !rows.length
  }
  function show(session) {
    const { analyser, samples, bins, context } = session
    const a = Number(reference.value)
    if (!reference.value || !reference.checkValidity()) {
      writeLabel(reading, '기준음을 400–480 Hz로 입력하세요.')
      main.hidden = true
      for (const r of rows) display(r.value, r.bar, null, '')
      return
    }
    analyser.getFloatTimeDomainData(samples)
    const hz = fundamental(samples, context.sampleRate)
    if (hz === null) display(reading, main, null, '')
    else {
      const target = rows.find(r => r.index === locked)?.pitch ?? Math.round(concertA + semitones * Math.log2(hz / a))
      display(reading, main, detune(hz, frequency(target, a)), pitchName(target) + ' · ' + hz.toFixed(1) + ' Hz · ')
    }
    if (rows.length) {
      analyser.getFloatFrequencyData(bins)
      const step = context.sampleRate / analyser.fftSize
      for (const row of rows) display(row.value, row.bar, stringCents(bins, step, row.pitch, a), '')
    }
  }
  const stopTracks = stream => stream.getTracks().forEach(track => track.stop())
  function stop(why = '') {
    const old = session
    if (!old) return
    session = null
    old.controller.abort()
    if (old.frame !== undefined) cancelAnimationFrame(old.frame)
    if (old.stream) stopTracks(old.stream)
    old.source?.disconnect()
    if (old.context) void old.context.close().catch(error => {
      if (!session) status.textContent = '오디오를 종료할 수 없습니다. ' + error.message
    })
    status.textContent = why
    reading.textContent = ''
    main.hidden = strings.hidden = hint.hidden = true
    mic.textContent = '마이크 튜너 켜기'
  }
  mic.onclick = async () => {
    if (session) return stop()
    if (!active()) return
    if (!navigator.mediaDevices?.getUserMedia || !globalThis.AudioContext) {
      status.textContent = '마이크나 Web Audio를 쓸 수 없습니다. HTTPS와 브라우저 지원을 확인하세요.'
      return
    }
    const request = session = { controller: new AbortController() }
    mic.textContent = '마이크 요청 취소'
    status.textContent = '마이크 권한 확인 중'
    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        audio: { echoCancellation: false, autoGainControl: false, noiseSuppression: false },
      })
      // A permission prompt can outlive this panel or the whole project.
      if (session !== request) return stopTracks(stream)
      request.stream = stream
      if (!active()) return stop()
      for (const track of stream.getAudioTracks()) {
        if (track.readyState === 'ended') return stop('마이크 연결이 끊겼습니다.')
        track.addEventListener('ended', () => stop('마이크 연결이 끊겼습니다.'), { signal: request.controller.signal })
      }
      const context = request.context = new AudioContext()
      const analyser = request.analyser = context.createAnalyser()
      analyser.fftSize = spectrumSize
      analyser.smoothingTimeConstant = 0
      request.samples = new Float32Array(analyser.fftSize)
      request.bins = new Float32Array(analyser.frequencyBinCount)
      request.source = context.createMediaStreamSource(stream)
      request.source.connect(analyser)
      await context.resume()
      if (session !== request) return
      mic.textContent = '마이크 끄기'
      status.textContent = '튜닝 중 · 이 기기에서만 분석'
      strings.hidden = hint.hidden = !rows.length
      let last = -Infinity
      function draw(now) {
        if (session !== request) return
        if (!active()) return stop()
        try {
          if (now - last >= frameMilliseconds) {
            show(request)
            last = now
          }
          request.frame = requestAnimationFrame(draw)
        } catch (error) { stop('튜너를 실행할 수 없습니다. ' + error.message) }
      }
      draw(performance.now())
    } catch (error) {
      if (session === request) stop('마이크를 열 수 없습니다. 입력 장치와 권한을 확인하세요. ' + error.message)
    }
  }
  return { stop, configure }
}
