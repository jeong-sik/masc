import { renderStems } from './audio-stems.mjs'
import { downloadBlob } from './score-download.mjs'
import { waveControls } from './wave-export-controls.mjs'

export function openWaveExport(host, { bridge, title, tracks, ranges, performance, mastering, backing, closed }) {
  if (bridge.signal.aborted) throw new DOMException('닫힌 프로젝트입니다.', 'AbortError')
  const { dialog, ui, fields, describe, read, busy } = waveControls({ bridge, title, tracks, ranges, mastering, backing })
  let current = null, disposed = false

  function status(text, error = false) {
    ui.message.textContent = text
    ui.message.classList.toggle('is-error', error)
  }

  function cancel() {
    if (!current) return
    const owner = current
    current = null
    owner.abort()
    busy(false)
    ui.progress.value = 0
    ui.progress.removeAttribute('aria-valuetext')
    status('변환을 취소했습니다.')
    if (!disposed) ui.run.focus()
  }

  function destroy() {
    if (disposed) return
    disposed = true
    bridge.signal.removeEventListener('abort', destroy)
    dialog.onclose = null
    cancel()
    ui.backing.checked = false
    dialog.remove()
    closed()
  }

  async function render() {
    if (current || disposed) return
    let plan
    try { plan = read() }
    catch (error) { busy(false); status(error.message, true); return }

    const request = new AbortController()
    current = request
    const { signal } = request
    const active = () => !disposed && current === request
    const check = () => {
      if (!active()) throw new DOMException('변환을 취소했습니다.', 'AbortError')
    }

    const withBacking = !!plan.options.backing
    const mix = withBacking ? (plan.options.backing.source.solo ? '반주 만들기' : '반주와 악기 소리 섞기') : '악기 소리 만들기'
    let stage, prefix = '', action = withBacking ? '반주를 준비합니다.' : '악기 음원을 준비합니다.'
    function progress(ratio) {
      if (!active()) return
      const percent = Math.floor(100 * ratio) + '%'
      ui.progress.value = ratio
      ui.progress.setAttribute('aria-valuetext', percent)
      status(prefix + action + ' · ' + percent)
    }

    // The renderer and codec report their own 0..1 progress. A completed
    // phase may still deliver a queued callback while the next one runs.
    function phase(notify, encoding) {
      const token = {}
      stage = token
      action = encoding ? plan.label + ' 인코딩' : mix
      function update(ratio) {
        if (active() && stage === token) notify(plan.format ? (Number(encoding) + ratio) / 2 : ratio)
      }
      update(0)
      return update
    }

    function wave(result, notify) {
      check()
      // GP note releases can extend the MIDI end by a different amount
      // on every track. End the full set at the last performed bar.
      let range = null
      if (plan.range) range = plan.range.ticks(result)
      else if (plan.stems && result.bars?.length) range = { startTick: 0, endTick: result.bars.at(-1).end }
      return bridge.renderWave(result.bytes, signal, { ...plan.options, range, onProgress: phase(notify, false) })
    }

    function encode(blob, notify) {
      check()
      return bridge.encodeAudio(blob, plan.format, signal, phase(notify, true))
    }

    async function part(track, index, notify) {
      check()
      stage = null
      prefix = (index + 1) + '/' + tracks.length + ' · ' + (track.name || '트랙') + ' · '
      status(prefix + '악기 음원을 준비합니다.')
      const source = await performance(track.id)
      const pcm = await wave(source, notify)
      check()
      return plan.format ? encode(pcm, notify) : pcm
    }

    busy(true)
    progress(0)
    ui.cancel.focus()
    try {
      let file
      if (plan.stems) {
        const zip = await bridge.loadScoreArchive()
        check()
        file = await renderStems({ tracks, extension: plan.extension, signal, progress, render: part, zip })
      } else {
        const source = withBacking ? await performance(undefined, { backing: true }) : await performance(plan.part?.id)
        const pcm = await wave(source, progress)
        file = plan.format ? await encode(pcm, progress) : pcm
      }
      check()
      if (!file?.size) throw new Error('내보낼 오디오 파일이 비어 있습니다.')
      downloadBlob(file, plan.fileName)
      status(plan.stems ? tracks.length + '개 트랙을 ZIP으로 묶었습니다.' :
        (withBacking ? '반주를 포함한 ' : '') + plan.label + ' 파일을 만들었습니다.')
    } catch (error) {
      if (active()) status(error.message, true)
    } finally {
      if (active()) {
        const refocus = dialog.ownerDocument.activeElement === ui.cancel
        current = null
        busy(false)
        if (refocus) ui.run.focus()
      }
    }
  }

  for (const field of fields) {
    // Committing the number on blur may happen between pressing and releasing
    // Export. Editing it changes no other controls. Leave the pressed button
    // intact and let read() validate the current value on activation.
    const editsLevel = field === ui.rmsDb
    field.addEventListener(editsLevel ? 'input' : 'change', () => {
      if (current || disposed) return
      if (editsLevel) field.removeAttribute('aria-invalid')
      else describe(field)
      status('')
    })
  }
  ui.run.onclick = render
  ui.cancel.onclick = cancel
  ui.close.onclick = destroy
  dialog.onkeydown = event => event.stopPropagation()
  dialog.oncancel = event => { event.preventDefault(); destroy() }
  dialog.onclose = destroy
  host.append(dialog)
  try { dialog.showModal() } catch (error) { dialog.remove(); throw error }
  bridge.signal.addEventListener('abort', destroy, { once: true })
  return { destroy }
}
