import { pickScores } from './batch-files.mjs'
import { gpBinaryFile } from './score-formats.mjs'
import { downloadBlob } from './score-download.mjs'
import { batchPanel, showGroups, showResults } from './batch-dialog-view.mjs'
import { choosePowerTabBar } from './powertab-dialog.mjs'

const empty = () => ({ selected: [], excluded: [], unsupported: [] })
const message = error => error?.message || '처음부터 다시 시도해 주세요.'

export function openBatchDialog(host, { run, closed }) {
  const { dialog, ui, filters, describe } = batchPanel()
  const skipped = new Set()
  let source = [], selected = [], request = null, prepared = null, disposed = false

  function controls() {
    const busy = !!request
    ui.setup.disabled = ui.target.disabled = busy
    ui.clear.disabled = busy || !source.length
    ui.run.hidden = busy
    ui.run.disabled = busy || !selected.length
    ui.run.classList.toggle('ms-primary', !prepared)
    ui.cancel.hidden = ui.progress.hidden = !busy
    ui.download.hidden = ui.download.disabled = busy || !prepared
  }

  function forget() {
    prepared = null
    ui.download.textContent = 'ZIP 다운로드'
    ui.report.hidden = true
    ui.results.replaceChildren()
    for (const count of [ui.succeeded, ui.failed, ui.outputs, ui.warnings]) count.textContent = '0'
    ui.run.textContent = '변환 시작'
    ui.message.textContent = ui.problem.textContent = ui.path.textContent = ''
    ui.progress.max = 1
    ui.progress.value = 0
  }

  function abort() {
    // A synchronous abort listener can itself report progress. Relinquish
    // ownership before signalling it so a retry starts with a clean view.
    const previous = request
    request = null
    previous?.abort()
  }

  function changeFile(file) {
    if (disposed || request) return
    if (skipped.has(file)) skipped.delete(file)
    else skipped.add(file)
    choose()
  }

  function choose() {
    if (disposed) return
    abort()
    forget()
    describe()
    let picked = empty()
    try {
      if (source.length) picked = pickScores(source, {
        recursive: ui.recursive.checked,
        extensions: filters.filter(field => field.checked).map(field => field.value),
      })
    } catch (error) { ui.problem.textContent = message(error) }
    selected = showGroups(ui, picked, skipped, changeFile)
    ui.textChoice.hidden = !selected.some(file => gpBinaryFile(file.name))
    ui.message.textContent = !source.length ? '파일이나 폴더를 고르세요.'
      : !selected.length ? '변환할 악보가 없습니다. 범위와 확장자를 확인하세요.'
        : source.length + '개 중 ' + selected.length + '개를 변환합니다.'
    controls()
  }

  function replace(files, folder = false) {
    source = files
    skipped.clear()
    ui.folderNote.hidden = !folder || files.every(file => file.webkitRelativePath)
    choose()
    ui.body.scrollTop = 0
  }

  function pick(input) {
    if (disposed || !input.files?.length) return
    const files = Array.from(input.files)
    input.value = ''
    replace(files, input === ui.folder)
  }

  function checkExtensions(checked) {
    for (const field of filters) field.checked = checked
    choose()
  }

  function retry(error) {
    ui.path.textContent = ''
    ui.progress.value = 0
    ui.report.hidden = !prepared
    ui.message.textContent = error ? '' : '변환을 취소했습니다. 고른 파일은 그대로입니다.'
    ui.problem.textContent = error ? message(error) : ''
    if (prepared) {
      ui.download.textContent = '직전 ZIP 다운로드'
      ui.message.textContent += ' 직전에 완성한 ZIP과 보고서를 유지합니다.'
    }
    ui.run.textContent = '다시 시도'
  }

  function cancel() {
    if (!request || disposed) return
    abort()
    retry()
    controls()
    ui.run.focus()
  }

  async function convert() {
    if (disposed || request || !selected.length) return
    // Only a changed selection or a completed replacement owns the last
    // download. A cancelled retry must not discard a finished archive.
    ui.problem.textContent = ''
    ui.report.hidden = true
    const owner = request = new AbortController()
    const files = selected.slice(), target = ui.target.value
    const current = () => !disposed && request === owner
    function progress({ completed, total, path }) {
      if (!current()) return
      ui.progress.max = total
      ui.progress.value = completed
      ui.message.textContent = completed + ' / ' + total + '개 변환 중'
      ui.path.textContent = path
    }
    controls()
    progress({ completed: 0, total: files.length, path: '' })
    ui.cancel.focus()
    try {
      const chooseFirstBar = question => choosePowerTabBar(host, question, {
        signal: owner.signal,
        stop() { if (current()) cancel() },
      })
      const choice = ui.textChoice.hidden ? {} : { gpEncoding: ui.gpEncoding.value }
      const output = await run({ files, target, signal: owner.signal, progress, chooseFirstBar, ...choice })
      if (!current()) return
      if (output.results.length !== files.length)
        throw new Error('선택한 파일 수와 변환 결과 수가 다릅니다. 다시 시도하세요.')
      if (prepared && (!output.blob || !output.results.some(row => !row.error && row.outputs.length))) {
        const reasons = output.results.map(row => row.path + ' · ' + (row.error || '이번 변환에서 사본을 만들지 못했습니다.'))
        throw new Error(reasons.join('\n'))
      }
      const saved = showResults(ui, output)
      if (saved) {
        prepared = { blob: output.blob, name: 'masc-scores-' + target + '.zip' }
        ui.download.textContent = 'ZIP 다운로드'
      }
      ui.message.textContent = saved
        ? saved + '개 성공 · ' + (files.length - saved) + '개 실패. ZIP에 사본과 보고서가 있습니다.'
        : '저장할 사본이 없습니다. 파일별 문제를 확인하세요.'
      ui.run.textContent = saved ? '전체 다시 변환' : '다시 시도'
      ui.body.scrollTop = ui.report.offsetTop
    } catch (error) {
      if (!current()) return
      retry(error?.name === 'AbortError' ? undefined : error ?? new Error('다시 시도해 주세요.'))
    } finally {
      if (current()) {
        const refocus = dialog.ownerDocument.activeElement === ui.cancel
        request = null
        ui.path.textContent = ''
        controls()
        if (refocus) (prepared ? ui.download : ui.run).focus()
      }
    }
  }

  function download() {
    if (disposed || request || !prepared) return
    try {
      downloadBlob(prepared.blob, prepared.name)
      ui.problem.textContent = ''
      ui.message.textContent = '브라우저에 ZIP 다운로드를 요청했습니다.'
    } catch (error) {
      ui.message.textContent = ''
      ui.problem.textContent = message(error)
    }
  }

  function destroy() {
    if (disposed) return
    disposed = true
    abort()
    forget()
    source = selected = []
    skipped.clear()
    for (const list of [ui.selectedList, ui.excludedList, ui.unsupportedList]) {
      list.onclick = null
      list.replaceChildren()
    }
    dialog.onclose = null
    if (dialog.open) dialog.close()
    dialog.remove()
    closed()
  }

  ui.pickFiles.onclick = () => ui.files.click()
  ui.pickFolder.onclick = () => ui.folder.click()
  ui.files.onchange = () => pick(ui.files)
  ui.folder.onchange = () => pick(ui.folder)
  ui.clear.onclick = () => {
    replace([])
    ui.pickFiles.focus()
  }
  ui.all.onclick = () => checkExtensions(true)
  ui.none.onclick = () => checkExtensions(false)
  ui.recursive.onchange = ui.extensions.onchange = ui.target.onchange = ui.gpEncoding.onchange = choose
  ui.run.onclick = convert
  ui.cancel.onclick = cancel
  ui.download.onclick = download
  ui.close.onclick = destroy
  dialog.onkeydown = event => event.stopPropagation()
  // Cancelling the native file picker also bubbles a cancel event. It
  // leaves the previous selection and its download available.
  dialog.oncancel = event => {
    if (event.target !== dialog) return
    event.preventDefault()
    destroy()
  }
  dialog.onclose = destroy
  choose()
  host.append(dialog)
  try { dialog.showModal() } catch (error) { dialog.remove(); throw error }
  return { destroy }
}
