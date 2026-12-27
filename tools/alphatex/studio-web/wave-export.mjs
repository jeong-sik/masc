import { downloadBlob } from './score-download.mjs'

function options(select, labels) {
  for (const [index, label] of labels.entries()) {
    const item = document.createElement('option')
    item.textContent = label
    item.value = String(index)
    select.append(item)
  }
}

export function openWaveExport(host, { bridge, title, tracks, ranges, performance, mastering, closed }) {
  if (bridge.signal.aborted) throw new DOMException('닫힌 프로젝트입니다.', 'AbortError')
  const dialog = document.createElement('dialog')
  dialog.className = 'ms-wave-export'
  dialog.setAttribute('role', 'dialog')
  dialog.setAttribute('aria-modal', 'true')
  dialog.setAttribute('aria-label', 'WAV 내보내기')
  dialog.innerHTML = `
    <header><h2>WAV 내보내기</h2><button data-wave="close" type="button">닫기</button></header>
    <p data-wave="title"></p>
    <div>
      <label>소리<select data-wave="track"></select></label>
      <label>구간<select data-wave="range"></select></label>
    </div>
    <p data-wave="source"></p>
    <p>원래 빠르기로 한 번 연주합니다. 연습 반주와 메트로놈은 제외합니다.</p>
    <label>출력 음량<select data-wave="level">
      <option value="peak">최대 음량 −1 dBFS로 맞추기</option>
      <option value="playback">재생 음량 유지 · 넘칠 때만 낮추기</option>
    </select></label>
    <label hidden>전체 효과<select data-wave="master">
      <option value="mix">마스터링 적용</option>
      <option value="dry">효과 끄기</option>
    </select></label>
    <small>44.1 kHz · 16비트 스테레오</small>
    <progress data-wave="progress" max="1" value="0" aria-label="오디오 변환" hidden></progress>
    <footer>
      <output data-wave="message" aria-live="polite"></output>
      <button data-wave="run" class="ms-primary" type="button">WAV 만들기</button>
      <button data-wave="cancel" type="button" hidden>변환 취소</button>
    </footer>`
  const ui = Object.fromEntries([...dialog.querySelectorAll('[data-wave]')].map(el => [el.dataset.wave, el]))
  ui.title.textContent = title
  ui.master.parentElement.hidden = !mastering?.enabled
  if (mastering?.enabled) ui.level.value = 'playback'
  options(ui.track, ['현재 믹스', ...tracks.map((track, index) => (index + 1) + '. ' + (track.name || '트랙'))])
  options(ui.range, ['곡 전체', ...ranges.map(range => range.label)])
  let current = null, disposed = false
  function describe() {
    ui.source.textContent = ui.track.value === '0'
      ? '현재 음소거와 솔로 설정을 적용합니다.'
      : '선택한 트랙만 내보냅니다. 음소거와 솔로 설정은 무시합니다.'
    status('')
  }
  function status(text, error = false) {
    ui.message.textContent = text
    ui.message.classList.toggle('is-error', error)
  }
  function busy(pending) {
    ui.master.disabled = ui.level.disabled = ui.track.disabled = ui.range.disabled = ui.run.hidden = pending
    ui.progress.hidden = ui.cancel.hidden = !pending
  }
  function cancel() {
    const owner = current
    current = null
    owner?.abort()
    busy(false)
    status('변환을 취소했습니다.')
  }
  function destroy() {
    if (disposed) return
    disposed = true
    bridge.signal.removeEventListener('abort', destroy)
    dialog.onclose = null
    cancel()
    dialog.remove()
    closed()
  }
  async function render() {
    if (current || disposed) return
    const request = new AbortController()
    current = request
    const selected = Number(ui.track.value) - 1, scope = Number(ui.range.value) - 1
    const part = tracks[selected]
    const active = () => !disposed && current === request
    const onProgress = ratio => {
      if (!active()) return
      ui.progress.value = ratio
      status(ratio ? '변환 중 ' + Math.round(100 * ratio) + '%' : '악기 음원을 준비합니다.')
    }
    busy(true)
    onProgress(0)
    try {
      const result = await performance(part?.id)
      if (!active()) return
      const range = scope < 0 ? null : ranges[scope].ticks(result)
      const file = await bridge.renderWave(result.bytes, request.signal, {
        range, onProgress, normalize: ui.level.value === 'peak',
        mastering: ui.master.value === 'mix' && mastering?.enabled ? mastering : null,
      })
      if (!active()) return
      const name = title + (part ? '-' + (selected + 1) + '-' + (part.name || '트랙') : '') +
        (scope < 0 ? '' : '-' + ranges[scope].label) + '.wav'
      downloadBlob(file, name)
      status('WAV 파일을 만들었습니다.')
    } catch (error) {
      if (active()) status(error.message, true)
    } finally {
      if (active()) {
        current = null
        busy(false)
      }
    }
  }
  ui.track.onchange = ui.range.onchange = describe
  ui.run.onclick = render
  ui.cancel.onclick = cancel
  ui.close.onclick = destroy
  dialog.onkeydown = event => event.stopPropagation()
  dialog.oncancel = event => { event.preventDefault(); destroy() }
  dialog.onclose = destroy
  describe()
  host.append(dialog)
  try { dialog.showModal() } catch (error) { dialog.remove(); throw error }
  bridge.signal.addEventListener('abort', destroy, { once: true })
  return { destroy }
}
