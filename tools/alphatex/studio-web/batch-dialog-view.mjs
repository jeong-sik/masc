import { scoreExtensions } from './score-formats.mjs'
import { gpTextOptions } from './gp-text.mjs'

const formats = new Map([
  ['gp', ['Guitar Pro (.gp)', '기존 GP는 첨부 파일까지 그대로 복사합니다. 다른 악보는 GP로 변환합니다.']],
  ['musicxml', ['MusicXML (.musicxml)', '다른 기보 편집기에서 열 수 있는 MusicXML로 변환합니다.']],
  ['mxl', ['압축 MusicXML (.mxl)', 'MusicXML 악보를 파일별로 압축합니다.']],
  ['mid', ['MIDI (.mid)', '악보의 연주 순서를 따릅니다. 지판과 기보 모양은 저장하지 않습니다.']],
  ['atex', ['AlphaTex (.atex)', '악보를 편집할 수 있는 AlphaTex 텍스트로 변환합니다.']],
  ['txt', ['텍스트 TAB (.txt)', '줄이 있는 트랙마다 TAB 파일을 하나씩 만듭니다.']],
])

function add(parent, tag, text) {
  const node = document.createElement(tag)
  if (text !== undefined) node.textContent = text
  parent.append(node)
  return node
}

export function batchPanel() {
  const dialog = document.createElement('dialog')
  dialog.className = 'ms-batch-dialog'
  dialog.setAttribute('role', 'dialog')
  dialog.setAttribute('aria-modal', 'true')
  dialog.setAttribute('aria-label', '여러 악보 변환')
  dialog.innerHTML = `
    <header>
      <div><h2>여러 악보 변환</h2>
        <p>이 기기에서 사본을 만듭니다. 원본과 열어 둔 악보는 그대로입니다.</p>
      </div>
      <button type="button" data-batch="close">닫기</button>
    </header>
    <div data-batch="body">
      <fieldset data-batch="setup" aria-label="변환 범위와 형식">
        <section class="ms-batch-source">
          <h3>원본 선택</h3>
          <div class="ms-batch-row">
            <button type="button" data-batch="pickFiles" autofocus>파일 선택</button>
            <input data-batch="files" type="file" aria-label="악보 파일 선택" multiple hidden>
            <button type="button" data-batch="pickFolder">폴더 선택</button>
            <input data-batch="folder" type="file" aria-label="악보 폴더 선택" webkitdirectory multiple hidden>
            <button type="button" data-batch="clear" disabled>비우기</button>
          </div>
          <p>새로 고르면 이전 목록과 결과를 교체합니다.</p>
          <p data-batch="folderNote" hidden>기기에서 폴더 경로를 받지 못했습니다. 경로가 없는 파일은 확장자만 확인합니다.</p>
          <label><input type="checkbox" data-batch="recursive" checked>하위 폴더 포함</label>
          <fieldset>
            <legend>원본 확장자</legend>
            <div data-batch="extensions"></div>
            <div class="ms-batch-row">
              <button type="button" data-batch="all">모두 선택</button>
              <button type="button" data-batch="none">모두 해제</button>
            </div>
          </fieldset>
        </section>
        <section class="ms-batch-files" aria-label="파일별 선택">
          <details open>
            <summary>변환 대상 <strong data-batch="selected">0</strong>개</summary>
            <ol data-batch="selectedList"></ol>
          </details>
          <details>
            <summary>선택에서 제외 <strong data-batch="excluded">0</strong>개</summary>
            <ol data-batch="excludedList"></ol>
          </details>
          <details>
            <summary>지원하지 않는 형식 <strong data-batch="unsupported">0</strong>개</summary>
            <ol data-batch="unsupportedList"></ol>
          </details>
        </section>
        <div class="ms-batch-format">
          <label>변환 형식<select data-batch="target"></select></label>
          <label data-batch="textChoice" hidden>GP3·4·5 문자셋<select data-batch="gpEncoding"></select></label>
          <p data-batch="format"></p>
        </div>
      </fieldset>
      <section data-batch="report" hidden>
        <h3>변환 결과</h3>
        <p>성공 <strong data-batch="succeeded"></strong>개 · 실패 <strong data-batch="failed"></strong>개
          · 사본 <strong data-batch="outputs"></strong>개 · 경고 <strong data-batch="warnings"></strong>건</p>
        <ol data-batch="results" aria-label="파일별 변환 결과"></ol>
      </section>
    </div>
    <footer>
      <progress data-batch="progress" max="1" value="0" aria-label="악보 변환 진행률" hidden></progress>
      <div class="ms-batch-status">
        <output data-batch="message" aria-live="polite"></output>
        <bdi data-batch="path" dir="auto"></bdi>
        <p data-batch="problem" role="alert"></p>
      </div>
      <div class="ms-batch-row">
        <button type="button" data-batch="run" class="ms-primary" disabled>변환 시작</button>
        <button type="button" data-batch="cancel" hidden>변환 취소</button>
        <button type="button" data-batch="download" class="ms-primary" hidden>ZIP 다운로드</button>
      </div>
    </footer>`

  const ui = Object.fromEntries([...dialog.querySelectorAll('[data-batch]')].map(node => [node.dataset.batch, node]))
  const filters = scoreExtensions.map(extension => {
    const label = add(ui.extensions, 'label')
    const field = add(label, 'input')
    field.type = 'checkbox'
    field.checked = true
    field.value = field.dataset.batchExtension = extension
    label.append(extension)
    return field
  })
  for (const [value, [name]] of formats) add(ui.target, 'option', name).value = value
  gpTextOptions(ui.gpEncoding)
  ui.target.value = 'gp'
  const describe = () => { ui.format.textContent = formats.get(ui.target.value)[1] }
  return { dialog, ui, filters, describe }
}

function showGroup(ui, key, files, action, change) {
  ui[key].textContent = String(files.length)
  const list = ui[key + 'List']
  const entries = document.createDocumentFragment()
  for (const [index, file] of files.entries()) {
    const item = add(entries, 'li'), path = file.webkitRelativePath || file.name
    add(item, 'bdi', path)
    const operation = action(file)
    if (!operation) {
      if (key === 'excluded') add(item, 'small', '범위 밖')
      continue
    }
    const label = operation === 'skip' ? '제외' : '다시 포함'
    const button = add(item, 'button', label)
    button.type = 'button'
    button.setAttribute('data-batch-' + operation, String(index))
    button.setAttribute('aria-label', path + ' ' + label)
  }
  list.replaceChildren(entries)
  list.onclick = event => {
    const button = event.target.closest('button')
    if (!button) return
    const index = Number(button.dataset.batchSkip ?? button.dataset.batchRestore)
    change(files[index])
    const near = Math.min(index, list.children.length - 1)
    const next = list.children[near]?.querySelector('button') ?? list.querySelector('button')
      ?? list.parentElement.querySelector('summary')
    next.focus()
  }
}

export function showGroups(ui, picked, skipped, change) {
  const selected = picked.selected.filter(file => !skipped.has(file))
  const omitted = picked.selected.filter(file => skipped.has(file))
  const manual = new Set(omitted)
  showGroup(ui, 'selected', selected, () => 'skip', change)
  showGroup(ui, 'excluded', omitted.concat(picked.excluded), file => manual.has(file) ? 'restore' : null, change)
  showGroup(ui, 'unsupported', picked.unsupported, () => null, change)
  return selected
}

export function showResults(ui, { blob, results }) {
  let succeeded = 0, copies = 0, alerts = 0
  const rows = document.createDocumentFragment()
  for (const { path, outputs, warnings, error } of results) {
    const saved = blob && !error && outputs.length > 0
    const item = add(rows, 'li')
    item.dataset.batchResult = saved ? 'ok' : 'failed'
    const title = add(item, 'h4')
    add(title, 'bdi', path)
    add(title, 'span', saved ? '성공' : '실패')
    if (saved) {
      succeeded++
      copies += outputs.length
      const files = add(item, 'ul')
      for (const name of outputs) add(files, 'li', name).dataset.batchOutput = ''
    } else {
      const reason = error || (outputs.length ? 'ZIP을 만들지 못했습니다.' : '저장할 사본이 없습니다.')
      add(item, 'p', reason).dataset.batchError = ''
    }
    if (warnings.length) {
      alerts += warnings.length
      add(item, 'strong', '확인할 점')
      const issues = add(item, 'ul')
      for (const warning of warnings) add(issues, 'li', warning).dataset.batchWarning = ''
    }
  }
  ui.results.replaceChildren(rows)
  ui.succeeded.textContent = String(succeeded)
  ui.failed.textContent = String(results.length - succeeded)
  ui.outputs.textContent = String(copies)
  ui.warnings.textContent = String(alerts)
  ui.report.hidden = false
  return succeeded
}
