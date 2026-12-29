import { showsStaff, showsTab } from './gp-screen.mjs'
import { writeLabel } from './studio-labels.mjs'

export function shell(host) {
  const dialog = document.createElement('dialog')
  dialog.className = 'ms-gp-editor'
  dialog.setAttribute('role', 'dialog')
  dialog.setAttribute('aria-modal', 'true')
  dialog.setAttribute('aria-label', 'GP 기보 편집')
  dialog.innerHTML = `
    <header>
      <strong>GP 기보</strong><h3 data-gp="title"></h3><small data-gp="dirty"></small>
      <div class="ms-gp-actions">
      <div class="ms-gp-panels" role="group" aria-label="악보 주위 도구">
        <button data-gp="showPalette" aria-label="편집 팔레트" title="편집 팔레트">
          <svg viewBox="0 0 24 20" aria-hidden="true"><rect x="2" y="2" width="20" height="16" rx="2"/><path d="M5 5h4v10H5z"/></svg>
        </button>
        <button data-gp="showOverview" aria-label="전체 트랙 보기" title="전체 트랙 보기">
          <svg viewBox="0 0 24 20" aria-hidden="true"><rect x="2" y="2" width="20" height="16" rx="2"/><path d="M5 11h14v4H5z"/></svg>
        </button>
        <button data-gp="showInspector" aria-label="설정 패널" title="설정 패널">
          <svg viewBox="0 0 24 20" aria-hidden="true"><rect x="2" y="2" width="20" height="16" rx="2"/><path d="M15 5h4v10h-4z"/></svg>
        </button>
      </div>
      <button data-gp="undo" title="실행 취소" aria-label="실행 취소">↶</button>
      <button data-gp="redo" title="다시 실행" aria-label="다시 실행">↷</button>
      <button data-gp="commands" title="악보 명령 검색과 단축키 설정 (?)" aria-haspopup="dialog" aria-keyshortcuts="Control+E Meta+E">명령</button>
      <select data-gp="zoom" aria-label="악보 확대율"></select>
      <button data-gp="focus" aria-pressed="false">악보만</button>
      <button data-gp="finishDesign" hidden>조판 마치기</button>
      <button data-gp="written" hidden title="악기별 기보로 돌아갑니다" aria-label="콘서트 톤 끄기" aria-pressed="true">콘서트 톤 ×</button>
      <button data-gp="play">처음부터 재생</button>
      <div class="ms-gp-transport" data-gp="transport"></div>
      <button data-gp="repeat">마디 반복</button>
      <button data-gp="print" aria-haspopup="dialog">기보 인쇄</button>
      <select data-gp="format" aria-label="내려받을 파일 형식">
        <option value="gp">Guitar Pro</option><option value="mid">MIDI</option><option value="atex">AlphaTex</option>
        <option value="musicxml">MusicXML</option><option value="mxl">압축 MusicXML</option>
        <option value="txt">텍스트 TAB</option></select>
      <button data-gp="download">내려받기</button>
      <button data-gp="midiOut" aria-haspopup="dialog">외부 MIDI</button>
      </div>
      <button data-gp="save" class="ms-primary">사본 저장</button>
      <button data-gp="close">닫기</button>
    </header>
    <div class="ms-gp-location">
      <select data-gp="track" aria-label="트랙"></select><select data-gp="staff" aria-label="보표"></select>
      <button data-gp="before" aria-label="앞 마디">‹</button>
      <label>마디<input data-gp="bar" type="number" min="1"></label><span data-gp="length"></span>
      <button data-gp="after" aria-label="다음 마디">›</button>
      <button data-gp="entry" title="악보에서 ↑↓로 줄을 고르고 숫자로 프렛을 입력합니다. Enter로 확정합니다." hidden></button>
      <button data-gp="span" aria-label="마디 구간 편집"></button>
      <button data-gp="clearSelection" aria-keyshortcuts="Escape" title="음표와 구간 선택 해제 (Esc)">선택 해제</button>
      <select data-gp="unit" aria-label="악보에서 드래그할 때">
        <option value="bars">마디 선택</option><option value="beats">박 선택</option>
        <option value="string">운지 이동</option>
      </select>
      <label>성부<select data-gp="voice"></select></label><label>박<select data-gp="beat"></select></label>
      <button data-gp="meter" aria-label="성부의 박자 확인"></button>
      <label>음표<select data-gp="note"></select></label>
      <select data-gp="profile" aria-label="화면 표기" title="현재 창에서만 표기를 바꿉니다. 사본의 표기는 트랙에서 설정하세요.">
        <option value="score-tab">파일 표기</option>
        <option value="score">오선보</option><option value="tab">TAB</option></select>
    </div>
    <div class="ms-gp-workspace">
     <div class="ms-gp-main">
      <div class="ms-gp-score-area">
        <section class="ms-gp-palette" data-gp="palette" aria-label="편집 팔레트" hidden></section>
        <div class="ms-gp-page">
          <section data-gp="scales" aria-label="현재 마디의 음계도" hidden></section>
          <div class="ms-score" data-gp="paper" tabindex="0" role="region" aria-label="편집 중인 GP 악보"></div>
        </div>
      </div>
      <div data-gp="divider"></div>
      <aside data-gp="inspector">
        <nav data-gp="tabs" aria-label="기보 도구"><button type="button" data-gp="moreTabs" aria-expanded="false">더 보기</button></nav>
        <section data-gp="tools"></section>
        <section data-gp="compose" aria-label="마디별 작곡 도우미" hidden></section>
        <section data-gp="instrument" aria-label="기보 악기 입력" hidden></section>
        <section data-gp="mix" aria-label="믹서와 마스터링" hidden></section>
        <section data-gp="practice" aria-label="선택 구간 연습" hidden></section>
        <section data-gp="recording" aria-label="악보에 맞춘 반주" hidden></section>
      </aside>
     </div>
     <div data-gp="overviewDivider" hidden></div>
     <section class="ms-gp-overview" data-gp="overview" aria-label="전체 트랙과 마디" hidden></section>
    </div>
    <footer><span data-gp="message" role="status"></span><span data-gp="caution"></span></footer>`
  host.append(dialog)
  return { dialog, ui: Object.fromEntries(Array.from(dialog.querySelectorAll('[data-gp]'), el => [el.dataset.gp, el])) }
}

const bounded = (i, items) => Number.isInteger(i) ? Math.max(0, Math.min(i, items.length - 1)) : 0
function options(select, values, selected) {
  // Moving between beats usually changes only the selected value. Keep
  // the track and staff controls mounted, including their scroll positions.
  const rows = select.options
  const kept = Math.min(rows.length, values.length)
  for (let i = 0; i < kept; i++) writeLabel(rows[i], values[i])
  for (let i = rows.length - 1; i >= kept; i--) rows[i].remove()
  if (values.length > kept) {
    const extra = document.createDocumentFragment()
    for (let i = kept; i < values.length; i++) {
      const option = document.createElement('option')
      option.value = String(i)
      option.textContent = values[i]
      extra.append(option)
    }
    select.append(extra)
  }
  if (select.value !== String(selected)) select.value = String(selected)
  if (select.disabled !== !values.length) select.disabled = !values.length
}

export function locate(ui, score, request, visible = index => [index]) {
  const track = bounded(request.track, score.tracks), part = score.tracks[track]
  const staff = bounded(request.staff, part.staves), stave = part.staves[staff]
  const tab = ui.profile.querySelector('option[value=tab]')
  const standard = ui.profile.querySelector('option[value=score]')
  const staves = visible(track).flatMap(i => score.tracks[i].staves)
  tab.disabled = !staves.some(s => showsStaff(s, 'tab'))
  standard.disabled = !staves.some(s => showsStaff(s, 'score'))
  if (ui.profile.selectedOptions[0]?.disabled) ui.profile.value = 'score-tab'
  const bar = bounded(request.bar, stave.bars), measure = stave.bars[bar]
  const slots = Array.from({ length: 4 }, (_, i) => String(i + 1) + (measure.voices[i] && !measure.voices[i].isEmpty ? '' : ' · 빈 성부'))
  const voice = bounded(request.voice, slots)
  const beats = measure.voices[voice]?.beats ?? []
  const beat = bounded(request.beat, beats), heads = beats[beat]?.notes ?? []
  const emptyString = request.note === -1 && heads.length && showsTab(stave, ui.profile.value)
  const note = emptyString ? -1 : bounded(request.note, heads)
  options(ui.track, score.tracks.map((t, i) => (i + 1) + ' · ' + t.name), track)
  options(ui.staff, part.staves.map((_, i) => '보표 ' + (i + 1)), staff)
  const single = part.staves.length === 1
  if (ui.staff.hidden !== single) ui.staff.hidden = single
  options(ui.voice, slots, voice)
  options(ui.beat, beats.map((b, i) => (i + 1) + (b.isRest ? ' · 쉼' : '')), beat)
  options(ui.note, heads.map(n => n.isStringed
    ? (stave.tuning.length + 1 - n.string) + '번 줄 · ' + n.fret + '프렛'
    : 'MIDI ' + n.realValue), note)
  if (ui.bar.value !== String(bar + 1)) ui.bar.value = String(bar + 1)
  if (ui.bar.max !== String(stave.bars.length)) {
    ui.bar.max = String(stave.bars.length)
    writeLabel(ui.length, '/ ' + stave.bars.length)
  }
  if (ui.before.disabled !== !bar) ui.before.disabled = !bar
  const last = bar + 1 >= stave.bars.length
  if (ui.after.disabled !== last) ui.after.disabled = last
  return { track, staff, bar, voice, beat, note, anchor: bounded(request.anchor ?? bar, score.masterBars) }
}
