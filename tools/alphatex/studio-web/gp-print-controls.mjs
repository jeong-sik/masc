import { gpPrintPapers, printFonts } from './gp-print-style.mjs'
import { makeOption } from './gp-option.mjs'

const tokens = {
  TITLE: '제목', SUBTITLE: '부제', ARTIST: '아티스트', ALBUM: '앨범', WORDS: '작사', MUSIC: '작곡',
  TABBER: '채보', COPYRIGHT: '저작권', TRACKS: '파트 이름', PAGE: '현재 쪽', PAGES: '전체 쪽 수',
}

export function controls(dialog, { tree, score, track, tracks, profile = 'source', concert = false, title, selection }, arrange) {
  dialog.innerHTML = `
    <header>
      <h2>GP 기보 인쇄</h2>
      <button data-gp-print="toggle" aria-pressed="false">인쇄 설정</button>
      <button data-gp-print="close">닫기</button>
    </header>
    <div class="ms-print-content">
      <fieldset data-gp-print="settings">
        <label>악보 제목<input data-gp-print="title"></label>
        <div class="ms-print-track-head">
          <strong>트랙</strong>
          <button data-gp-print="current">현재 파트</button>
          <button data-gp-print="visible">화면의 트랙</button>
          <button data-gp-print="all">총보</button>
        </div>
        <div class="ms-print-tracks" data-gp-print="tracks"></div>
        <label>콘서트 톤 · 실음으로 인쇄<input data-gp-print="concert" type="checkbox"></label>
        <label>공통 보표<select data-gp-print="profile" title="선택한 표기는 이 인쇄본에만 적용합니다.">
          <option value="source">파일 표기</option>
          <option value="score-tab">오선보 + TAB</option>
          <option value="score">오선보</option>
          <option value="tab">TAB</option>
          <option value="numbered">숫자보</option>
          <option value="slash">리듬 슬래시</option>
        </select></label>
        <label>트랙 이름<select data-gp-print="trackNames">
          <option value="source">악보에 저장된 표시</option>
          <option value="first">첫 단에만</option>
          <option value="all">모든 단에</option>
          <option value="hidden">숨기기</option>
        </select></label>
        <div class="ms-print-options">
          <label>시작 마디<input data-gp-print="first" type="number" min="1" value="1" required></label>
          <label>끝 마디<input data-gp-print="last" type="number" min="1" required></label>
        </div>
        <p>도돌이표를 펼치지 않은 원래 마디 번호로 고르세요.</p>
        <div class="ms-print-marks" data-gp-print="scaleOption">
          <label><input data-gp-print="scales" type="checkbox">선택한 구간의 Studio 음계도를 부록에 넣기</label>
        </div>
        <div class="ms-print-options">
          <label>용지<select data-gp-print="paper"></select></label>
          <label>방향<select data-gp-print="orientation">
            <option value="portrait">세로</option><option value="landscape">가로</option>
          </select></label>
          <label>여백 (mm)<input data-gp-print="margin" type="number" min="0" step="any" value="12" required></label>
          <label>오선 높이 (mm)<select data-gp-print="staff">
            <option>4</option><option>5</option><option>6</option><option selected>7</option>
            <option>8</option><option>9</option><option>10</option><option>12</option>
          </select></label>
        </div>
        <div class="ms-print-marks">
          <label><input data-gp-print="separateMargins" type="checkbox">네 방향 여백 따로 지정</label>
        </div>
        <div class="ms-print-options" data-gp-print="margins" hidden>
          <label>위 (mm)<input data-gp-print="marginTop" type="number" min="0" step="any" value="12"></label>
          <label>아래 (mm)<input data-gp-print="marginBottom" type="number" min="0" step="any" value="12"></label>
          <label>왼쪽 (mm)<input data-gp-print="marginLeft" type="number" min="0" step="any" value="12"></label>
          <label>오른쪽 (mm)<input data-gp-print="marginRight" type="number" min="0" step="any" value="12"></label>
        </div>
        <label>줄바꿈<select data-gp-print="layout">
          <option value="auto">용지에 맞춤</option><option value="source">악보에 저장된 단 구성</option>
          <option value="1">한 단에 1마디</option><option value="2">한 단에 2마디</option>
          <option value="3">한 단에 3마디</option><option value="4">한 단에 4마디</option>
          <option value="6">한 단에 6마디</option><option value="8">한 단에 8마디</option>
          <option value="custom">마디 수 직접 입력</option>
        </select></label>
        <label data-gp-print="customCount" hidden>한 단의 마디 수
          <input data-gp-print="barsPerRow" type="number" min="1" value="4">
        </label>
        <details open>
          <summary>마디별 줄바꿈</summary>
          <div class="ms-gp-print-fields">
            <label>이 마디 뒤에서 줄바꿈<input data-gp-print="breakAfter" placeholder="예시 4, 8, 12"></label>
            <label>다음 마디와 같은 줄에 두기<input data-gp-print="keepAfter" placeholder="예시 5, 9-11"></label>
            <p>마지막 마디를 제외한 번호를 입력하세요. 지정한 곳에서는 연속된 쉼표를 마디별로 표시합니다.</p>
          </div>
        </details>
        <details>
          <summary>단과 보표 간격</summary>
          <div class="ms-print-options">
            <label>단 사이 (mm)<input data-gp-print="systemGap" type="number" min="0" max="50" step="any" value="4"></label>
            <label>보표 사이 (mm)<input data-gp-print="staffGap" type="number" min="0" max="50" step="any" value="0"></label>
            <label>트랙 사이 (mm)<input data-gp-print="trackGap" type="number" min="0" max="50" step="any" value="1"></label>
          </div>
        </details>
        <details>
          <summary>글꼴과 글자 크기</summary>
          <div class="ms-gp-print-fields">
            <label>글꼴<select data-gp-print="font"></select></label>
            <div class="ms-print-options">
              <label>글자 (%)<input data-gp-print="textScale" type="number" min="50" max="200" value="100"></label>
              <label>TAB (%)<input data-gp-print="tabScale" type="number" min="50" max="200" value="100"></label>
            </div>
            <p>음표에는 악보 전용 글꼴을 씁니다.</p>
          </div>
        </details>
        <details>
          <summary>머리말과 꼬리말</summary>
          <div class="ms-gp-print-fields">
            <label>머리말<input data-gp-print="header" placeholder="%TITLE% · %ARTIST%"></label>
            <label>꼬리말<input data-gp-print="footer" value="%TRACKS%"></label>
            <label>넣을 정보<select data-gp-print="token"></select></label>
            <div class="ms-print-options">
              <button data-gp-print="addHeader">머리말에 넣기</button>
              <button data-gp-print="addFooter">꼬리말에 넣기</button>
            </div>
            <p>%PAGE%를 직접 넣으면 쪽 번호를 따로 붙이지 않습니다.</p>
          </div>
        </details>
        <div class="ms-print-marks">
          <label><input data-gp-print="credits" type="checkbox" checked>첫 쪽 곡 정보</label>
          <label><input data-gp-print="barNumbers" type="checkbox" checked>마디 번호</label>
          <label><input data-gp-print="pageNumbers" type="checkbox" checked>쪽 번호 자동 추가</label>
        </div>
      </fieldset>
      <div class="ms-print-browser">
        <div class="ms-print-nav">
          <select data-gp-print="view" aria-label="미리보기 방식">
            <option value="page">한 쪽씩</option>
            <option value="row">가로로 이어 보기</option>
            <option value="grid">격자로 보기</option>
          </select>
          <button data-gp-print="prev" aria-label="이전 쪽">‹</button>
          <output data-gp-print="number"></output>
          <button data-gp-print="next" aria-label="다음 쪽">›</button>
          <button data-gp-print="zoom" aria-pressed="false">실제 크기</button>
        </div>
        <div data-gp-print="preview" class="ms-print-preview" role="region" tabindex="0" aria-label="GP 인쇄 미리보기"></div>
      </div>
    </div>
    <footer>
      <span role="status" data-gp-print="status"></span>
      <div>
        <button data-gp-print="svg">현재 쪽 SVG</button>
        <button data-gp-print="png">현재 쪽 PNG</button>
        <button data-gp-print="print" class="ms-primary">전체 쪽 인쇄 · PDF</button>
      </div>
    </footer>`
  for (const button of dialog.querySelectorAll('button')) button.type = 'button'
  const ui = Object.fromEntries([...dialog.querySelectorAll('[data-gp-print]')].map(el => [el.dataset.gpPrint, el]))
  ui.title.value = score.title || title || ''
  ui.scaleOption.hidden = !tree?.diagrams?.size
  // The GP editor follows the file's staff flags in its ScoreTab mode.
  ui.profile.value = profile === 'score-tab' ? 'source' : profile
  ui.concert.checked = concert
  ui.first.max = ui.last.max = ui.last.value = String(score.masterBars.length)
  if (selection) {
    ui.first.value = String(selection.first + 1)
    ui.last.value = String(selection.last + 1)
  }
  for (const size of gpPrintPapers.keys()) ui.paper.append(makeOption(size, size))
  for (const [id, { label }] of printFonts) ui.font.append(makeOption(label, id))
  for (const [key, name] of Object.entries(tokens)) ui.token.append(makeOption(name + ' · %' + key + '%', '%' + key + '%'))
  const visible = new Set(tracks ?? [track])
  const parts = score.tracks.map((part, i) => {
    const row = document.createElement('div')
    row.className = 'ms-print-options'
    const label = document.createElement('label')
    const box = document.createElement('input')
    box.type = 'checkbox'
    box.checked = visible.has(i)
    label.append(box, (i + 1) + ' · ' + part.name)
    const select = document.createElement('select')
    select.dataset.gpPrintProfile = String(i)
    select.setAttribute('aria-label', (i + 1) + ' · ' + part.name + ' 인쇄 보표')
    select.disabled = !box.checked
    select.append(makeOption('공통', ''))
    const fretted = part.staves.some(s => s.isStringed && !s.isPercussion)
    for (const option of ui.profile.options) {
      if (!fretted && (option.value === 'score-tab' || option.value === 'tab')) continue
      if (option.value === 'numbered' && part.staves.every(s => s.isPercussion)) continue
      select.append(makeOption(option.textContent, option.value))
    }
    box.onchange = () => { select.disabled = !box.checked }
    row.append(label, select)
    ui.tracks.append(row)
    return { box, select }
  })
  function choose(predicate) {
    parts.forEach(({ box, select }, i) => {
      box.checked = predicate(i)
      select.disabled = !box.checked
    })
    arrange()
  }
  ui.current.onclick = () => choose(i => track === i)
  ui.all.onclick = () => choose(() => true)
  ui.visible.hidden = !tracks || visible.size === score.tracks.length || visible.size === 1 && visible.has(track)
  ui.visible.onclick = () => choose(i => visible.has(i))
  function insert(field) {
    field.setRangeText(ui.token.value, field.selectionStart, field.selectionEnd, 'end')
    field.focus()
    arrange()
  }
  ui.addHeader.onclick = () => insert(ui.header)
  ui.addFooter.onclick = () => insert(ui.footer)
  ui.settings.oninput = ({ target }) => {
    if (target === ui.margin)
      for (const field of [ui.marginTop, ui.marginRight, ui.marginBottom, ui.marginLeft]) field.value = target.value
    if (target.type === 'text' || target.type === 'number') arrange()
  }
  ui.settings.onchange = ({ target }) => {
    if (target === ui.token) return
    ui.margin.disabled = ui.separateMargins.checked
    ui.margins.hidden = !ui.separateMargins.checked
    ui.customCount.hidden = ui.layout.value !== 'custom'
    if (target.type === 'checkbox' || target.tagName === 'SELECT') arrange()
  }
  function options() {
    const margins = ui.separateMargins.checked ? {
      left: ui.marginLeft.valueAsNumber, right: ui.marginRight.valueAsNumber,
      top: ui.marginTop.valueAsNumber, bottom: ui.marginBottom.valueAsNumber,
    } : undefined
    return {
      title: ui.title.value.trim(), profile: ui.profile.value, tracks: parts.flatMap(({ box }, i) => box.checked ? [i] : []),
      profiles: parts.map(({ select }) => select.value || ui.profile.value), trackNames: ui.trackNames.value,
      concert: ui.concert.checked,
      first: ui.first.valueAsNumber, last: ui.last.valueAsNumber, staff: Number(ui.staff.value),
      paper: ui.paper.value, orientation: ui.orientation.value, margin: ui.margin.valueAsNumber, margins,
      layout: ui.layout.value === 'custom' ? ui.barsPerRow.value : ui.layout.value,
      breakAfter: ui.breakAfter.value, keepAfter: ui.keepAfter.value, font: ui.font.value,
      textScale: ui.textScale.valueAsNumber, tabScale: ui.tabScale.valueAsNumber,
      systemGap: ui.systemGap.valueAsNumber, staffGap: ui.staffGap.valueAsNumber, trackGap: ui.trackGap.valueAsNumber,
      header: ui.header.value, footer: ui.footer.value, credits: ui.credits.checked,
      barNumbers: ui.barNumbers.checked, pageNumbers: ui.pageNumbers.checked, scales: ui.scales.checked,
    }
  }
  return { ui, options }
}
