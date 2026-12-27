import { makeOption } from './gp-option.mjs'

const labels = { wav: 'WAV', aiff: 'AIFF', mp3: 'MP3', ogg: 'Ogg Vorbis', flac: 'FLAC' }
const kbps = [96, 128, 160, 192, 224, 256, 320]
const integers = (start, end) => Array.from({ length: end - start + 1 }, (_, i) => start + i)
const mp3Quality = integers(0, 9), oggQuality = integers(-1, 10), compression = integers(0, 8)
const minimumRms = -60

function choices(field, values, initial) {
  for (const n of values) field.append(makeOption(n, n))
  field.value = String(initial)
}

function number(field, allowed) {
  const value = Number(field.value)
  if (!field.value || !allowed.includes(value)) throw new Error('압축 설정을 확인하세요.')
  return value
}

function encoding(ui) {
  switch (ui.format.value) {
    case 'wav': return null
    case 'aiff': return { kind: 'aiff' }
    case 'flac': return { kind: 'flac', compression: number(ui.compression, compression) }
    case 'ogg': return { kind: 'ogg', quality: number(ui.oggQuality, oggQuality) }
    case 'mp3': {
      const mode = ui.mp3Mode.value
      if (mode === 'cbr') return { kind: 'mp3', rateControl: { mode, kbps: number(ui.kbps, kbps) } }
      if (mode === 'vbr') return { kind: 'mp3', rateControl: { mode, quality: number(ui.mp3Quality, mp3Quality) } }
      throw new Error('MP3 비트율 방식을 고르세요.')
    }
    default: throw new Error('오디오 형식을 고르세요.')
  }
}

function sound(ui, mastering, stems) {
  const options = {
    normalize: ui.level.value === 'peak',
    mastering: ui.master.value === 'mix' && mastering?.enabled ? { ...mastering } : null,
  }
  if (ui.level.value === 'rms') {
    const value = ui.rmsDb.valueAsNumber
    if (!ui.rmsDb.value || !Number.isFinite(value) || value < minimumRms || value > 0) {
      ui.rmsDb.setAttribute('aria-invalid', 'true')
      ui.rmsDb.focus()
      throw new Error('RMS는 −60에서 0 dBFS 사이로 입력하세요.')
    }
    options.rmsDb = value
  } else if (!options.normalize && ui.level.value !== 'playback') {
    throw new Error('출력 음량을 고르세요.')
  }
  if (ui.metronome.checked) options.metronome = true
  if (ui.countIn.checked) options.countIn = true
  if (stems) options.stems = true
  return options
}

export function waveControls({ bridge, title, tracks, ranges, mastering, backing }) {
  const canEncode = typeof bridge.encodeAudio === 'function'
  const canZip = typeof bridge.loadScoreArchive === 'function' && tracks.length > 0
  const heading = canEncode ? '오디오 내보내기' : 'WAV 내보내기'
  const dialog = document.createElement('dialog')
  dialog.className = 'ms-wave-export'
  dialog.setAttribute('role', 'dialog')
  dialog.setAttribute('aria-modal', 'true')
  dialog.setAttribute('aria-label', heading)
  dialog.innerHTML = `
    <header><h2></h2><button data-wave="close" type="button">닫기</button></header>
    <p data-wave="title"></p>
    <fieldset>
      <legend>트랙과 구간</legend>
      <div class="ms-wave-export-fields">
        <label>소리<select data-wave="track"></select></label>
        <label>구간<select data-wave="range"></select></label>
      </div>
      <p data-wave="source"></p>
      <div class="ms-wave-clicks">
        <label><input type="checkbox" data-wave="countIn">한 마디 준비 박</label>
        <label><input type="checkbox" data-wave="metronome">메트로놈</label>
      </div>
      <div data-wave="backingRow" hidden>
        <label><input type="checkbox" autocomplete="off" data-wave="backing">반주 포함</label>
        <span data-wave="backingName"></span>
        <small data-wave="backingSolo" hidden>‘반주만 듣기’가 켜져 있습니다. 반주를 포함하면 악기 소리가 빠집니다.</small>
      </div>
      <small>원래 빠르기로 한 번 연주합니다.</small>
    </fieldset>
    <fieldset>
      <legend>파일 형식</legend>
      <div class="ms-wave-export-fields">
        <label>형식<select data-wave="format"></select></label>
        <label hidden>MP3 비트율 방식<select data-wave="mp3Mode">
          <option value="cbr">고정 비트율 (CBR)</option>
          <option value="vbr">가변 비트율 (VBR)</option>
        </select></label>
        <label hidden>비트율 (kbps)<select data-wave="kbps"></select></label>
        <label hidden>MP3 품질 (0~9)<select data-wave="mp3Quality"></select></label>
        <label hidden>Vorbis 품질 (−1~10)<select data-wave="oggQuality"></select></label>
        <label hidden>FLAC 압축 단계 (0~8)<select data-wave="compression"></select></label>
      </div>
      <small data-wave="encoding"></small>
    </fieldset>
    <fieldset>
      <legend>음량과 효과</legend>
      <div class="ms-wave-export-fields">
        <label>출력 음량<select data-wave="level">
          <option value="peak">최대 음량 −1 dBFS로 맞추기</option>
          <option value="playback">재생 음량 유지 · 넘칠 때만 낮추기</option>
          <option value="rms">평균 음량 (RMS) 맞추기</option>
        </select></label>
        <label hidden>목표 RMS (dBFS)<input data-wave="rmsDb" type="number" max="0" step="any" value="-18"></label>
        <label hidden>전체 효과<select data-wave="master">
          <option value="mix">마스터링 적용</option>
          <option value="dry">효과 끄기</option>
        </select></label>
      </div>
      <p data-wave="rmsLimit" hidden>최대 음량이 한도를 넘으면 목표 RMS보다 낮춥니다.</p>
      <p data-wave="relative" hidden>트랙마다 음량을 맞추면 악기 사이의 음량 차이가 달라집니다. 그대로 두려면 재생 음량 유지를 고르세요.</p>
    </fieldset>
    <footer>
      <progress data-wave="progress" max="1" value="0" aria-label="오디오 변환" hidden></progress>
      <output data-wave="message" aria-live="polite"></output>
      <button data-wave="run" class="ms-primary" type="button">WAV 만들기</button>
      <button data-wave="cancel" type="button" hidden>변환 취소</button>
    </footer>`
  const ui = Object.fromEntries([...dialog.querySelectorAll('[data-wave]')].map(el => [el.dataset.wave, el]))
  dialog.querySelector('h2').textContent = heading
  ui.title.textContent = title
  ui.master.parentElement.hidden = !mastering?.enabled
  ui.level.value = mastering?.enabled ? 'playback' : 'peak'
  ui.rmsDb.min = String(minimumRms)
  ui.track.append(makeOption('현재 믹스', 0))
  tracks.forEach((track, i) => ui.track.append(makeOption((i + 1) + '. ' + (track.name || '트랙'), i + 1)))
  if (canZip) ui.track.append(makeOption('모든 트랙을 따로 저장 (ZIP)', 'stems'))
  ui.range.append(makeOption('곡 전체', 0))
  ranges.forEach((range, i) => ui.range.append(makeOption(range.label, i + 1)))
  for (const [key, name] of Object.entries(labels)) if (canEncode || key === 'wav') ui.format.append(makeOption(name, key))
  ui.track.value = ui.range.value = '0'
  ui.format.value = 'wav'
  ui.mp3Mode.value = 'cbr'
  ui.master.value = 'mix'
  choices(ui.kbps, kbps, 192)
  choices(ui.mp3Quality, mp3Quality, 2)
  choices(ui.oggQuality, oggQuality, 5)
  choices(ui.compression, compression, 5)

  // The recording belongs to the editor. Only an explicit choice for
  // this mix and range passes it to the renderer, never to a stem.
  const { source, volume, name } = backing ?? {}
  const available = typeof name === 'string' && !!name.trim() && !!source &&
    Number.isFinite(volume) && volume > 0 && volume <= 1
  const recording = available ? name + ' · 음량 ' + volume.toLocaleString('ko-KR', { style: 'percent', maximumFractionDigits: 2 })
    : '반주 파일과 음량을 확인하세요.'
  ui.backingRow.hidden = !backing

  function describeSource(clear) {
    const mix = ui.track.value === '0', clicks = ui.countIn.checked || ui.metronome.checked
    if (clear || !mix || !available) ui.backing.checked = false
    ui.backing.disabled = ui.track.disabled || !mix || !available
    ui.backingSolo.hidden = !mix || !available || !source.solo
    ui.backingName.textContent = recording + (mix ? '' : ' · 현재 믹스에서만 포함할 수 있습니다.')
    ui.backing.setAttribute('aria-description', ui.backingName.textContent +
      (ui.backingSolo.hidden ? '' : ' · ' + ui.backingSolo.textContent))
    if (ui.track.value === 'stems') {
      ui.source.textContent = '음소거와 솔로 설정을 무시하고 모든 트랙을 같은 시각에 맞춥니다.' +
        (clicks ? ' 선택한 클릭은 각 파일에 넣습니다.' : '')
    } else if (!mix) ui.source.textContent = '선택한 트랙만 내보냅니다. 음소거와 솔로 설정은 무시합니다.'
    else if (ui.backing.checked && source.solo)
      ui.source.textContent = clicks ? '반주와 선택한 클릭만 내보냅니다.' : '반주만 내보냅니다.'
    else ui.source.textContent = '현재 음소거와 솔로 설정을 적용합니다.'
  }

  function describe(changed) {
    const stems = ui.track.value === 'stems', format = ui.format.value
    const mp3 = format === 'mp3', rms = ui.level.value === 'rms'
    ui.mp3Mode.parentElement.hidden = !mp3
    ui.kbps.parentElement.hidden = !mp3 || ui.mp3Mode.value !== 'cbr'
    ui.mp3Quality.parentElement.hidden = !mp3 || ui.mp3Mode.value !== 'vbr'
    ui.oggQuality.parentElement.hidden = format !== 'ogg'
    ui.compression.parentElement.hidden = format !== 'flac'
    ui.rmsDb.parentElement.hidden = ui.rmsLimit.hidden = !rms
    ui.rmsDb.removeAttribute('aria-invalid')
    ui.relative.hidden = !stems || ui.level.value === 'playback'
    describeSource(changed === ui.track || changed === ui.range)
    ui.encoding.textContent = mp3 || format === 'ogg' ? '44.1 kHz · 스테레오 · 손실 압축'
      : format === 'flac' ? '44.1 kHz · 16비트 스테레오 · 무손실 압축' : '44.1 kHz · 16비트 스테레오 PCM'
    ui.run.textContent = (stems ? 'ZIP' : labels[format]) + ' 만들기'
  }

  function read() {
    const stems = ui.track.value === 'stems', extension = ui.format.value
    const index = Number(ui.track.value) - 1
    if (!ui.track.value || (stems ? !canZip : index >= 0 && !tracks[index])) throw new Error('내보낼 트랙을 고르세요.')
    const part = stems || index < 0 ? null : tracks[index]
    const range = ui.range.value === '0' ? null : ranges[Number(ui.range.value) - 1]
    if (range === undefined) throw new Error('내보낼 구간을 고르세요.')
    const trackName = part ? '-' + (index + 1) + '-' + (part.name || '트랙') : ''
    const scope = range ? '-' + range.label : ''
    const fileName = title + trackName + scope + (stems ? '-tracks-' + extension + '.zip' : '.' + extension)
    const format = encoding(ui), options = sound(ui, mastering, stems)
    if (available && ui.track.value === '0' && !ui.backing.disabled && ui.backing.checked)
      options.backing = { source, volume }
    return { stems, part, range, extension, fileName, label: labels[extension], format, options }
  }

  const fields = dialog.querySelectorAll('input,select')
  function busy(pending) {
    for (const field of fields) field.disabled = pending
    ui.format.disabled = pending || !canEncode
    ui.run.hidden = pending
    ui.progress.hidden = ui.cancel.hidden = !pending
    describeSource(!pending)
  }
  describe()
  busy(false)
  return { dialog, ui, fields, describe, read, busy }
}
