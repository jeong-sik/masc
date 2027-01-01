import { bindArrangementPort } from './arrangement-port.mjs'
import { arrangementPanel } from './arrangement-panel.mjs'
import { barsSelection, selectionBar, selectionSpan, proposalAudition } from './proposal-audition.mjs'
import { noteTarget, projectKeepers, requestVariation } from './score-chat.mjs'
import { activeKeys } from './score-numbered.mjs'
import { keyOnward, withKey } from './section-keys.mjs'
import { chordMidi, noteMidi, plainly, scaleMidi } from './note-midi.mjs'
import { keeperAccessPanel } from './keeper-access.mjs'
import { fileSounds, lacksChannel, neutralSound, newPartSound, partLane, partSoundAt, trackSoundAt, trackSounds, validatePartRoutes } from '../studio-performance.mjs'
import { keepMenusInside } from './menu-place.mjs'
import { contextMenu, isMenuKey, onMac } from './context-menu.mjs'
import { playbackPreparation } from './playback.mjs'
import { instrumentName, instrumentOptions } from './instruments.mjs'
import { pianoRoll, pitchName, arrangementView, observeStudioGestures, trackColor, studioPalette, rhythmTicks, keyName, rollRows } from './piano-roll.mjs'
import { updateControl, writeLabel } from './studio-labels.mjs'
import { trackPanel, trackChoice } from './track-panel.mjs'
import { joining } from './note-joins.mjs'
import { editOverlaps, phraseOf, placed, portAt, quantized, shifted, stepOccupancy, stepPortProblem, tieTarget } from './note-edits.mjs'
import { changedTracks, isSameState, stepsAfterSave, stepsOnTop, stepTo, takenIn } from './song-merge.mjs'
import { barClip, clearing, clipLength, landing, laneNotes } from './bar-clip.mjs'
import { clipboardPlaces, resolvePlace } from './clipboard-places.mjs'
import { barTakes, takeKeys, takeNames } from './bar-takes.mjs'
import { takeButtons } from './take-buttons.mjs'
import { toolChoice } from './tool-choice.mjs'
import { lengthSteps, lengthened, untilNextBeat } from './note-lengths.mjs'
import { fields, inAnotherKey, sourceEditsFor, scoreBody, checkedDraft, fingering, retuned, keptNotation, notesIn, rewritten, transformed, withJoins } from './score-draft.mjs'
import { emptySheet, instrumentFor, joinedStaves, joinsFor, playable, sameScoreValue, staffFor, stringsFor, withSection, withStaff } from '../studio-sheet.mjs'
import { editBars, scoreSong, writtenEnd } from './score-bars.mjs'
import { scoreWorkspace } from './score-workspace.mjs'
import { scoreLesson, steps } from './score-lesson.mjs'
import { manual } from './studio-manual.mjs'
import { fingersFor, fretAt } from './score-fingering.mjs'
import { noteById, noteCandidates, notesFor, noteInView, prepareTrackPositions, replaceNoteValues } from './note-index.mjs'
import { beatFrom, beatUntil, spanOf, struckAt, struckBefore, struckIn, withoutBeats, withRoom } from './note-beats.mjs'
import { noteTime } from './roll-readout.mjs'
import { openMidiScore } from './midi-score.mjs'
import { currentMidiScore } from './midi-score-source.mjs'
import { GpBinarySource, gpBinaryFile, isPowerTab, parseAlphaTex, powerTabPreview, scoreExtensions, scoreSource } from './score-formats.mjs'
import { choosePowerTabBar } from './powertab-dialog.mjs'
import { readStudioScore } from './gp-staff-input.mjs'
import { openGpText } from './gp-text.mjs'
import { practiceControls } from './practice.mjs'
import { backingTrack } from './backing-track.mjs'
import { instrumentInput } from './instrument-input.mjs'
import { mountScorePrint } from './score-print.mjs'
import { downloadBlob } from './score-download.mjs'
import { openWaveExport } from './wave-export.mjs'
import { openAsciiImport } from './ascii-import.mjs'
import { openBatchDialog } from './batch-dialog.mjs'
import { convertBatch } from './batch-run.mjs'
import { showGpEditor } from './gp-editor.mjs'
import { drawOriginalPart } from './gp-preview.mjs'
import { originalViewport, watchScoreWidth } from './score-width.mjs'
import { compositionAudition, transitionMidi, passageMidi } from './composition-audition.mjs'

const decode = (data) => Uint8Array.from(atob(data), (c) => c.charCodeAt(0))
// PTB stays the original for downloads and revision comparison. The
// notation engine, editor and embedded backing all read its GP copy.
const notationFile = project => project.gpSource ?? project.source
const gpArchive = project => project.kind === 'gp' && notationFile(project)?.name.toLowerCase().endsWith('.gp')
const clamp = (n, low, high) => Math.min(high, Math.max(low, n))
const isConflict = (error) => ['conflict', 'conflict_cas'].includes(error?.code)
function download(file, type) {
  downloadBlob(new Blob([decode(file.data)], { type }), file.name)
}
function labelButton(name, handler) {
  const b = document.createElement('button')
  b.type = 'button'
  b.textContent = name
  b.onclick = handler
  return b
}
function meterAt(song, tick) {
  let start = 0,
    bar = 1,
    n = 4,
    d = 4,
    nextMeter = Infinity
  for (const meter of song.meters) {
    if (meter.tick > tick) { nextMeter = meter.tick; break }
    bar += Math.ceil((meter.tick - start) / ((song.ppq * 4 * n) / d))
    start = meter.tick
    n = meter.numerator
    d = meter.denominator
  }
  const beats = Math.floor((tick - start) / ((song.ppq * 4) / d))
  bar += Math.floor(beats / n)
  const beat = 1 + (beats % n)
  const barTicks = (song.ppq * 4 * n) / d
  return {
    bar,
    beat,
    barTicks,
    barStart: start + Math.floor((tick - start) / barTicks) * barTicks,
    beatTicks: song.ppq * 4 / d, meterStart: start, nextMeter,
    label: bar + '.' + beat,
  }
}
function beatAt(song, tick) {
  const { barStart, beatTicks: ticks } = meterAt(song, tick)
  return { start: barStart + Math.floor((tick - barStart) / ticks) * ticks, ticks }
}

// The slider under the transport is at most 25rem wide.
const widestSeek = 400

export function mountStudio(host, bridge) {
  host.innerHTML = `
  <section class="music-studio" aria-label="Music Studio">
    <header class="ms-appbar">
      <h2>Music Studio</h2>
      <span class="ms-app-rule"></span>
      <h3 data-el="name"></h3><span class="ms-save-state" data-el="saved"></span>
      <details class="ms-popover ms-library" data-el="libraryMenu"><summary>프로젝트</summary>
        <div><label>저장한 프로젝트<select data-el="library" aria-label="프로젝트"></select></label>
          <span data-el="libraryStatus" role="status" hidden></span><button data-el="refreshLibrary">목록 새로고침</button>
          <button data-el="midiScore" aria-haspopup="dialog" hidden>MIDI에서 악보 만들기</button>
          <button data-el="textTab" aria-haspopup="dialog" hidden>텍스트 TAB 붙여넣기</button>
          <button data-el="batch" aria-haspopup="dialog" hidden>여러 악보 변환</button>
          <form data-el="newForm"><input data-el="title" aria-label="새 프로젝트 제목" placeholder="새 프로젝트 제목"><button data-el="create" type="submit">새 MIDI 곡</button>
            <button data-el="createGuitar" type="submit">새 기타 악보</button></form></div></details>
      <button data-el="import">파일 열기</button><input data-el="file" type="file" accept=".wav,.wave,.mid,.midi,.rmi,.rmid,${scoreExtensions.join(',')},.cpr,.dawproject" hidden>
      <details class="ms-popover ms-import-details" data-el="warnings" hidden><summary>가져오기 정보</summary><div><ul data-el="warningList"></ul></div></details>
      <button data-el="cprShow" hidden>Cubase 편곡 보기</button>
      <button class="ms-primary" data-el="save" aria-keyshortcuts="Control+S Meta+S" title="프로젝트 저장 (⌘S · Ctrl+S)">저장</button>
      <details class="ms-popover ms-keeper" data-el="keeperMenu" hidden></details>
      <details class="ms-popover ms-files" data-el="fileMenu"><summary aria-label="프로젝트 파일 작업" title="파일 작업">···</summary><div>
        <button data-el="copy">다른 이름으로 저장</button><button data-el="reload">저장본 다시 열기</button>
        <button data-el="gpTextCopy" aria-haspopup="dialog" hidden>원본 문자셋 바꿔 다시 가져오기</button>
        <button data-el="scoreFromProject" aria-haspopup="dialog" hidden>연주를 악보로 옮기기</button>
        <button data-el="export">MIDI 내보내기</button><button data-el="exportGp" hidden>GP 악보 내보내기</button>
        <button data-el="exportWave" aria-haspopup="dialog" hidden>오디오 내보내기</button>
        <button data-el="original">원본 다운로드</button></div></details>
      ${manual}
    </header>
    <div class="ms-start" data-el="start" hidden>
      <div class="ms-start-grid" aria-hidden="true"></div>
      <div class="ms-start-pane">
        <h3>새 프로젝트</h3>
        <form data-el="startForm"><label>곡 이름<input data-el="startTitle" type="text" placeholder="Untitled"></label>
          <button class="ms-primary" type="submit">새 MIDI 곡</button><button data-el="startGuitar" type="submit">새 기타 악보</button></form>
        <button data-el="startLesson" title="연습용 악보에서 음 찍기부터 스케일 연습까지 직접 해 봅니다">따라 하며 배우기</button>
        <button data-el="startImport">파일에서 열기</button>
        <button data-el="startMidiScore" aria-haspopup="dialog" hidden>MIDI에서 악보 만들기</button>
      </div>
      <section class="ms-start-library"><h3>저장한 프로젝트</h3><p data-el="recentStatus" role="status" hidden></p>
        <div data-el="recent"></div><button data-el="retryLibrary" hidden>목록 다시 불러오기</button></section>
    </div>
    <section class="ms-cpr" data-el="inspect" hidden aria-label="Cubase 프로젝트">
      <header><div><h3 data-el="cprTitle"></h3><p data-el="cprInfo"></p></div>
        <div class="ms-cpr-actions"><button data-el="cprLibrary" class="ms-primary" hidden>라이브러리에 넣기</button><button data-el="cprLibraryNew" hidden>새 프로젝트로 넣기</button>
        <button data-el="cprReturn">작업실로 돌아가기</button></div></header>
      <div class="ms-cpr-view" data-el="cprArrange"></div>
      <p class="ms-cpr-coverage" data-el="cprCoverage" role="status"></p>
      <details class="ms-cpr-sections"><summary>프로젝트 섹션</summary><ul data-el="cprSections"></ul></details>
      <p>라이브러리에 넣으면 MIDI 트랙을 들으며 새 파트를 더할 수 있고, 권한을 준 Keeper가 이 프로젝트를 읽습니다. 원본 CPR은 바뀌지 않습니다.</p>
      <button data-el="cprImport">다른 파일 열기</button>
    </section>
    <section class="ms-audio" data-el="audio" aria-label="WAV 샘플 편집기" hidden></section>
    <section class="ms-document" data-el="document" hidden>
      <div class="ms-transport">
        <div class="ms-view-tabs ms-joined"><button data-el="rollView" aria-keyshortcuts="V" title="피아노 롤로 보기 · V">피아노 롤</button><button data-el="scoreView" aria-keyshortcuts="V" title="악보와 TAB으로 보기 · V">악보 · TAB</button>
          <button data-el="sourceView" hidden>원본 악보</button></div>
        <div class="ms-controls ms-joined"><button data-el="stop" title="정지">정지</button><button data-el="play" title="재생 / 일시정지 · Space">재생</button></div>
        <output class="ms-position" data-el="time" aria-label="재생 위치 (마디.박)"></output>
        <button class="ms-tempo" data-el="meter" title="이 마디의 빠르기와 박자 바꾸기"></button><input data-el="seek" type="range" aria-label="재생 위치" min="0">
        <div class="ms-practice"><label data-el="speedLabel">빠르기<select data-el="speed" aria-label="재생 빠르기"><option value="1">100%</option><option value=".9">90%</option><option value=".8">80%</option><option value=".7">70%</option><option value=".6">60%</option><option value=".5">50%</option></select></label>
          <button data-el="scales" title="음계를 골라 지판을 보며 메트로놈에 맞춰 칩니다">스케일 연습</button><button data-el="metronome" aria-pressed="false">메트로놈</button><button data-el="countIn" aria-pressed="false" title="재생하기 전에 한 마디를 셉니다">한 마디 세기</button></div>
        <details class="ms-popover ms-loop" data-el="loopMenu"><summary>구간 반복 <span data-el="loopNow">끔</span></summary>
          <div><button data-el="loop" aria-pressed="false">A–B 반복</button>
            <label>A<input data-el="loopA" type="number" min="0" step=".25" value="0" aria-label="반복 시작 (4분음표)"></label>
            <label>B<input data-el="loopB" type="number" min=".25" step=".25" value="4" aria-label="반복 끝 (4분음표)"></label>
            <p>4분음표로 센 자리입니다.<br>마디를 고르면 그 마디로 맞춥니다.</p></div></details>
        <details class="ms-popover ms-tool-choice" data-el="toolChoice"></details>
      </div>
      <section class="ms-arrangement" aria-label="Arrangement">
        <div class="ms-arr-title">
          <h3><button data-el="toggleTracks" aria-expanded="true" title="트랙 목록 접기">트랙 <span data-el="count"></span></button></h3>
          <details class="ms-popover ms-add" data-el="addMenu"><summary aria-label="악기 트랙 추가" title="악기 트랙 추가">＋</summary>
            <div><label>새 파트 악기<select data-el="instrument" aria-label="새 파트 악기"><option value="bass">Bass</option><option value="drums">Drums</option><option value="piano">Piano</option><option value="guitar">Guitar</option></select></label><button data-el="addTrack">파트 추가</button></div></details>
        </div><div class="ms-arr-ruler" data-el="ruler"></div>
        <div class="ms-arr-rows" data-el="tracks" role="region" tabindex="0" aria-label="트랙 목록"></div>
        <div data-el="trackSize" role="separator" tabindex="0" aria-orientation="horizontal" aria-label="트랙 목록 높이"
          title="끌거나 ↑↓로 높이 조절 · 두 번 클릭하면 원래 높이" hidden></div>
      </section>
      <section class="ms-edit-zone">
        <div class="ms-bars"><div class="ms-editor-bar">
          <h3 data-el="trackHeading"><span data-el="trackName"></span><select data-el="trackChoice" aria-label="편집 트랙" title="편집할 트랙 선택" hidden></select></h3>
          <div class="ms-sound"><select data-el="program" aria-label="악기"></select>
            <label data-el="levelLabel">볼륨 <input data-el="level" type="range" min="0" max="127"><output data-el="levelText"></output></label>
            <label data-el="panLabel">좌우 <input data-el="pan" type="range" min="0" max="127"><output data-el="panText"></output></label></div>
          <button data-el="gpEditor" aria-haspopup="dialog" hidden>GP 기보 편집</button>
          <select data-el="profile" aria-label="악보 형식"><option value="score-tab">악보 + TAB</option><option value="tab">TAB</option><option value="score">오선보</option>
            <option value="numbered">숫자보</option><option value="slash">리듬 슬래시</option></select>
          <div data-el="printHost"></div>
          <select data-el="paperZoom" aria-label="악보 확대" hidden>
            <option value=".75">75%</option><option value="1" selected>100%</option>
            <option value="1.25">125%</option><option value="1.5">150%</option><option value="2">200%</option>
          </select>
          <div data-el="rollTools" class="ms-tools"><label>음 길이·격자 <select data-el="snap"><option value="1">1/1</option><option value="2">1/2</option><option value="4">1/4</option><option value="8">1/8</option><option value="16" selected>1/16</option><option value="32">1/32</option><option value="64">1/64</option></select></label>
            <label data-el="feelLabel">리듬 <select data-el="feel"><option value="straight">기본</option><option value="dotted">점음표</option><option value="double-dotted">겹점음표</option><option value="triplet">셋잇단음표</option></select></label>
            <button data-el="setLength" title="고른 음을 이 길이와 리듬으로 바꿉니다">고른 음에 적용</button>
            <div class="ms-group ms-joined"><button data-el="prev" aria-label="이전 구간" title="이전 구간">‹</button><select data-el="zoom" aria-label="피아노롤 표시 범위"><option value="4">4박</option><option value="8">8박</option><option value="16" selected>16박</option><option value="32">32박</option><option value="64">64박</option></select><button data-el="next" aria-label="다음 구간" title="다음 구간">›</button></div>
            <div class="ms-group ms-joined"><button data-el="down" aria-label="낮은 옥타브" title="낮은 옥타브">−8va</button><button data-el="up" aria-label="높은 옥타브" title="높은 옥타브">+8va</button></div>
          </div>
        </div>
        <div class="ms-score-tools" data-el="scoreTools" hidden></div></div>
        <div class="ms-edit-row" data-el="editRow">
          <div class="ms-edit-always">
          <div class="ms-group ms-joined"><button data-el="undo" title="실행 취소 (⌘Z·Ctrl+Z)">↶ 실행 취소</button><button data-el="redo" aria-label="다시 실행" title="다시 실행 (⇧⌘Z·Ctrl+Shift+Z)">↷</button></div>
          <div class="ms-group ms-joined" data-el="clipboard" role="group" aria-label="복사와 붙여넣기">
            <button data-el="copyNotes" title="고른 음이나 마디 복사 (⌘C·Ctrl+C)">복사</button>
            <button data-el="cutNotes" title="고른 음이나 마디를 잘라내고 쉼표로 남깁니다 (⌘X·Ctrl+X)">잘라내기</button>
            <button data-el="pasteNotes" title="음은 커서에, 마디는 고른 마디부터 덮어씁니다. 다른 트랙을 고르고 누르면 그 트랙에 붙습니다 (⌘V·Ctrl+V)">붙여넣기</button></div>
          <button data-el="delete" title="고른 음 지우기 (Delete)">음 지우기</button>
          <select data-el="copyTracks" aria-label="복사하고 잘라낼 트랙" hidden><option value="">이 트랙</option><option value="every">모든 트랙</option></select>
          <div class="ms-takes" data-el="takes" role="group" aria-label="구간 비교" hidden></div></div>
          <div class="ms-edit-bar" data-el="editTools" role="toolbar" aria-label="고른 음과 마디 편집" hidden></div>
        </div>
        <div data-el="score" class="ms-score" tabindex="0" role="region" title="마디 클릭으로 이동, Shift+클릭으로 구간 반복" aria-label="원본 악보"></div>
        <div data-el="editor" class="ms-editor">
          <div data-el="paper" hidden></div>
          <p data-el="unavailable" role="status" hidden></p>
          <div class="ms-roll" data-el="roll"></div>
          <div class="ms-inspector" data-el="properties" role="group" aria-label="음표 속성"><span class="ms-note-name" data-el="noteName"></span>
            <button type="button" data-el="noteDetails" class="ms-note-details" hidden aria-keyshortcuts="I" title="고른 음의 높이, 시작, 길이와 세기를 편집합니다 (I)">
              <span data-el="pickedTime"></span><span>속성 I</span></button>
            <button data-el="insert" title="음을 넣고 다음 자리로 갑니다 (Enter)">음 넣기 ↵</button>
            <button data-el="rest" title="고른 음을 쉼표로 바꾸거나 음 하나 길이만큼 건너뜁니다 (R)">쉼표 R</button>
            <span data-el="entryHint"></span>
            <div class="ms-note-values" data-el="noteValues">
              <span data-el="notePosition" class="ms-note-position"></span>
              <select data-el="timeUnit" aria-label="음표 시간 단위" title="시작과 길이의 단위 · 곡 처음은 0 · 1박은 4분음표"><option value="beat">박</option><option value="tick">틱</option></select>
              <label title="MIDI 음높이 0–127">음높이 <input data-el="pitch" type="number" min="0" max="127"></label>
              <label title="곡 처음부터의 위치 · 0부터 시작합니다.">시작 <input data-el="tick" type="number" min="0" step="any"></label>
              <label title="선택한 단위로 음표의 길이를 조절합니다.">길이 <input data-el="duration" type="number" min="0" step="any"></label>
              <label title="MIDI 세기 1–127">세기 <input data-el="velocity" type="number" min="1" max="127"></label>
              <button data-el="apply" title="고른 음에 적용합니다 (입력 칸에서 Enter)">적용</button>
              <button data-el="cancelProperties" title="속성 입력을 취소합니다 (Esc)" disabled>취소</button>
              <button data-el="quantize" title="고른 음의 시작을 격자에 맞춥니다 (Q)">격자 맞춤</button></div>
          </div>
        </div>
      </section>
      <div class="ms-collaboration">
        <details data-el="inputTools" hidden></details>
        <details class="ms-scale-drill" data-el="scalePractice" hidden></details>
        <div data-el="composition"></div>
        <details class="ms-score-coach" data-el="coach" hidden></details>
        <details class="ms-arrange-panel" data-el="arrangePanel" hidden></details>
      </div>
    </section>
    <div class="ms-notice" data-el="notice"><div><p class="ms-message" data-el="message" role="status"></p>
      <button data-el="closeMessage" aria-label="알림 닫기" title="알림 닫기" hidden>×</button></div></div>
    <section class="ms-lesson" data-el="lesson" aria-label="따라 하며 배우기" hidden></section>
  </section>`
  const ui = Object.fromEntries(Array.from(host.querySelectorAll('[data-el]'), (el) => [el.dataset.el, el]))
  let song, timing,
    draft,
    baseline,
    selectedTrack,
    // IDs of the picked notes. The inspector shows the last one, and leaves empty
    // the fields the others do not share with it.
    picked = [],
    mixed = [],
    // What was copied last: notes, or whole bars of one or of every track.
    clipboard = null,
    entry = null,
    past = [],
    future = [],
    score,
    view = 'roll'
  let inspecting = false, waveEditor, cubaseView, gpEditor, waveExport, tabImport
  // Only beat copies can travel between projects opened by this Studio.
  // Closing the workspace releases its clipboard without a storage write.
  const gpClipboard = {}
  const places = clipboardPlaces()
  const span = () => Number(ui.zoom.value)
  let first = 0,
    high = 78,
    octaves = 2,
    tick = 0,
    maxTick = 0,
    // Where the last bar with music ends. A loop can reach past it.
    songEnd = 0,
    solo = new Set(),
    mute = new Set()
  let barBoxes = new Map(),
    written,
    scoreCursor = null,
    lastBar = null,
    anchor = null
  // The place that the last change of the view opened, with the playhead as it was then,
  // and the notation that it left.
  let openedAt = 0, headThen = 0, notationView = 'score'
  let owner = 0,
    busy = false,
    // The range that repeats, in ticks.
    loop = null,
    // What the player does: it is idle, it is loading a song, or it is playing it.
    mode = 'idle',
    pausedTick = null,
    // The song as the player gets it, until an edit changes it.
    made = null
  ui.fileMenu.onclick = (e) => {
    if (e.target.tagName === 'BUTTON') ui.fileMenu.open = false
  }
  let disposed = false, libraryRequest = null, initialOpen = null
  const active = () => !disposed && !bridge.signal.aborted
  const canTranscribe = !!(bridge.notationEngine && bridge.drawScore && bridge.loadScoreArchive)
  let midiScore
  ui.midiScore.hidden = ui.startMidiScore.hidden = !canTranscribe
  const accessPanel = bridge.keeperAccess && keeperAccessPanel(ui.keeperMenu, bridge.keeperAccess, active)
  const arrangements = bridge.arrangements ?? bindArrangementPort(import.meta.url, bridge.signal, bridge.keeperAccess)
  const samples = compositionAudition(bridge, {
    pause() { stop(false); notePlayer.stop() },
    status(text, before) { if (!before || ui.message.textContent === before) message(text) },
    failed: fail,
  })
  const takePlayer = arrangements && proposalAudition(bridge, (error) => { stopTake(); fail(error) })
  let range, rangeAnchor, rangeFocus
  const proposals = arrangements && arrangementPanel(ui.arrangePanel, arrangements, {
    active,
    rangeLabel(row) {
      if (!song || song.revision !== row.expected_revision) return ''
      const span = selectionSpan(song, row.start_tick, row.end_tick - 1, Math.max(row.end_tick, maxTick))
      return span ? span.firstBar + '–' + span.lastBar + '마디' : ''
    },
    stopAudition: stopTake,
    // A Cubase song's audio tracks with events, any of which a request can
    // take as its source.
    audioTracks: async target => (await bridge.command({ op: 'arrangement', id: target.id }))
      .tracks.filter(t => t.kind === 'Audio' && t.events.length).map(({ index, name }) => ({ index, name: name || '오디오 ' + (index + 1) })),
    barsRange: (first, last) => song ? barsSelection(song, first, last, maxTick) : null,
    audition: async (row, key) => {
      if (busy || dirty() || pendingValues() || row.expected_revision !== song.revision || row.project_id !== song.id)
        throw new Error('제안의 저장본을 열어 미리 들어주세요.')
      stop(false)
      notePlayer.stop()
      const source = key === 'swap' && all().find(t => t.id === row.part_id)
      return takePlayer.play({ song, proposal: row, proposed: key !== 'original', audibleTracks: audibleTrackIds(),
        sound: source ? soundAt(source, {}, row.start_tick) : undefined })
    },
    // Drums share one channel. A phrase for them fits in the place of the bars only when it was asked for there.
    canReplace(row) {
      const t = all().find(t => t.id === row.part_id)
      return !!t && writableTrack(t) && (!!row.replace || row.channel !== 9 && t.channel !== 9)
    },
    replace(row) {
      const t = all().find(t => t.id === row.part_id), { start_tick: startTick, end_tick: endTick } = row
      if (selectedTrack !== t.id) chooseTrack(t.id)
      const notes = row.notes.map(({ tick, duration, pitch, velocity }) => newNote(t, { tick, duration, pitch, velocity }))
      const next = inPlace({ startTick, endTick }, [{ t, notes }])
      // The bars from before stay as another version, to hear the two in turns.
      const bars = selectionSpan(timing, startTick, endTick - 1, Math.max(endTick, maxTick))
      if (song.midi) checkedDraft(song, next.draft)
      if (!takes && isOver(bars, { startTick, endTick })) startTakes(bars)
      const before = takes?.active(), after = isOver(takes?.range, { startTick, endTick }) && takes.free()
      if (after) takes.choose(after, draft, draft)
      replaceBars(next, { startTick, endTick })
      return after ? { before, after } : null
    },
    apply: async row => {
      if (busy || dirty() || pendingValues() || row.project_id !== song.id) throw new Error('현재 편집을 먼저 저장하세요.')
      const state = viewport()
      return operation(async () => {
        stopTake()
        const applied = await arrangements.action('apply_arrangement', { project_id: row.project_id, request_id: row.request_id })
        if (applied.state !== 'applied') throw new Error('편곡의 적용 결과를 다시 확인하세요.')
        if (active()) await open({ op: 'open', id: row.project_id }, { reload: true, restore: state })
        return applied
      }, true)
    },
  })
  function stopTake() {
    notation.stopScales()
    samples.stop()
    takePlayer?.stop()
    proposals?.listening(null)
  }
  const preparePositions = prepareTrackPositions()
  const all = () => [...draft.tracks, ...draft.parts]
  const isCurrent = t => t.id === selectedTrack
  const track = () => draft.tracks.find(isCurrent) ?? draft.parts.find(isCurrent)
  const pickedNotes = () => {
    const notes = picked.length && track()?.notes
    return notes ? notesFor(notes, new Set(picked)) : []
  }
  const lead = () => {
    const notes = picked.length && track()?.notes
    return notes ? noteById(notes, picked.at(-1)) : undefined
  }
  const writableTrack = (t, within = draft) => within.parts.includes(t) || ['midi', 'dawproject'].includes(song.kind)
  const writable = () => writableTrack(track())
  const dirty = () => draft !== baseline
  // A part keeps its sound in its own fields, a track of the source what was changed about it.
  const soundOf = (t) => (draft.parts.includes(t) ? t : t.sound ?? {})
  function soundAt(t, { channel = t.channel, port }, tick) {
    const settings = fileSounds(song, draft.sheet)
    if (draft.parts.includes(t)) return partSoundAt(settings, t, tick)
    return trackSoundAt(settings, { port: port ?? portAt(t, tick), channel }, tick, t.sound)
  }
  const step = () => rhythmTicks(song.ppq, Number(ui.snap.value), ui.feel.value)
  // The length of the notes to come, while none is picked.
  function chooseLength(name) {
    const before = [ui.snap.value, ui.feel.value]
    if (name === 'dot') ui.feel.value = ui.feel.value === 'dotted' ? 'straight' : 'dotted'
    else ui.snap.selectedIndex = clamp(ui.snap.selectedIndex + (name === 'shorter' ? 1 : -1), 0, ui.snap.options.length - 1)
    if (!step()) {
      [ui.snap.value, ui.feel.value] = before
      message('이 파일의 MIDI 해상도에서 정확히 적을 수 없는 길이입니다.')
    }
    configureRhythm()
    drawRoll()
  }
  function configureRhythm() {
    if (!step()) {
      ui.feel.value = 'straight'
      if (!step()) ui.snap.value = '4'
    }
    const unavailable = '이 파일의 MIDI 해상도에서 정확히 표현할 수 없는 음가입니다.'
    for (const option of ui.snap.options) {
      option.disabled = !rhythmTicks(song.ppq, Number(option.value), ui.feel.value)
      option.title = option.disabled ? unavailable : ''
    }
    for (const option of ui.feel.options) {
      option.disabled = !rhythmTicks(song.ppq, Number(ui.snap.value), option.value)
      option.title = option.disabled ? unavailable : ''
    }
  }
  const message = (text, failed = false) => {
    if (!active()) return
    writeLabel(ui.message, text)
    updateControl(ui.closeMessage, { hidden: !text })
    ui.notice.classList.toggle('is-error', failed)
  }
  function fail(error) {
    message(error?.message ?? String(error), true)
  }
  // Keep events from this editor in input order. A slow or unavailable Lane
  // cannot delay editing, and its failure never replaces the musician's error.
  let pendingDiagnostic = Promise.resolve()
  function diagnostic(event, outcome, reason) {
    if (!active()) return
    pendingDiagnostic = pendingDiagnostic.then(() => {
      if (bridge.signal.aborted) return
      if (bridge.recordDiagnostic) return bridge.recordDiagnostic(event, outcome, reason)
      return bridge.command({ op: 'record-diagnostic', event, outcome, reason })
    }).catch(() => {})
  }
  const pointed = contextMenu(host.querySelector('.music-studio'), {
    arrange: () => openRangeMenu(selectedTrack),
    // The cursor moves on past a fret that goes in. What was chosen is about the place before that.
    settle(control) {
      const at = picked.length ? null : insertionPoint()
      if (!notation.keepTyped()) return false
      if (control === ui.insert) return true
      if (at) placeEntry(at.tick, at.pitch, at.velocity, at.string)
      return false
    },
  })
  const stopObservingGestures = observeStudioGestures(host, event =>
    diagnostic(event, 'unsupported', 'not_implemented'))
  async function saveProject(command) {
    try {
      const result = await bridge.command(command)
      diagnostic('project_save', 'ok', 'saved')
      return result
    } catch (error) {
      if (isConflict(error) && error?.studioSaveDisposition !== 'unconfirmed') diagnostic('project_save', 'error', 'conflict')
      else if (error?.studioSaveDisposition === 'rejected') diagnostic('project_save', 'error', 'save_rejected')
      else diagnostic('project_save', 'outcome_unknown', 'receipt_unconfirmed')
      throw error
    }
  }
  function listen(el, fn) {
    el.onclick = async () => {
      try {
        await fn()
      } catch (e) {
        fail(e)
      }
    }
  }
  function beforeUnload(e) {
    if (song && (dirty() || pendingValues()) || gpEditor?.dirty()) {
      e.preventDefault()
      e.returnValue = ''
    }
  }
  window.addEventListener('beforeunload', beforeUnload)
  // Each value has the browser style and lay out the slider again. With every picture of a
  // song that plays, that took longer than all the rest that moves. The thumb goes on once
  // it has a pixel to go, and shows the exact place when the music stops. A key moves the
  // slider on from the value it holds and a screen reader reads that value, so for them it
  // is exact at any time.
  function showSeek(exact = mode !== 'playing' || ui.seek.matches(':focus-visible')) {
    if (!exact && Math.abs(tick - Number(ui.seek.value)) * widestSeek < maxTick) return
    ui.seek.value = String(tick)
  }
  function updateTime(value, follow = false) {
    tick = Math.max(0, Math.round(value))
    const beat = meterAt(timing, tick)
    const gp = song.bars?.findLast((b) => b.tick <= tick)
    const tempo = timing.tempos.findLast((t) => t.tick <= tick)
    const meter = timing.meters.findLast((m) => m.tick <= tick)
    writeLabel(ui.time, String(gp ? gp.index + 1 : beat.bar).padStart(3, '0') + '.' + String(beat.beat).padStart(2, '0'))
    writeLabel(ui.meter, Math.round(tempo.bpm) + ' BPM · ' + meter.numerator + '/' + meter.denominator)
    if (view === 'source' && scoreCursor && !range && mode !== 'playing') {
      scoreCursor.hidden = true
      lastBar = null
    } else if (view === 'source' && gp && lastBar !== gp.index && scoreCursor) {
      lastBar = gp.index
      const box = barBoxes.get(gp.index)
      scoreCursor.hidden = !box
      if (box) {
        Object.assign(scoreCursor.style, {
          left: box.x + 'px',
          top: box.y + 'px',
          width: box.w + 'px',
          height: box.h + 'px',
        })
        if (
          follow &&
          (box.y + box.h <= ui.score.scrollTop || box.y >= ui.score.scrollTop + ui.score.clientHeight)
        )
          ui.score.scrollTop = box.y
      }
    }
    arrangement.position(tick)
    notation.position(tick, follow)
    backing.position()
    showSeek()
    // The page does not turn under a drag, which would carry its notes along.
    if (follow && !roll.dragging() && (tick < first || tick >= first + song.ppq * span())) {
      first = Math.floor(tick / (song.ppq * span())) * song.ppq * span()
      // Paging the hidden roll would cancel an in-progress staff drag.
      if (view === 'roll') drawRoll()
    } else roll.position(tick)
  }
  // The instruments that a new part can have, with the name of the part.
  const newParts = { bass: ['Bass', 33], drums: ['Drums', 0], piano: ['Piano', 0], guitar: ['Guitar', 29] }
  // A SoundFont keeps its drum kits in a bank of their own.
  const soundWith = (drums, program) => ({ bank: drums ? 128 : 0, program })
  // An instrument is up to ten megabytes, so it is asked for before the first note is.
  const bringSounds = (sounds) => bridge.bringInstruments?.(sounds)
  const notePlayer = bridge.createPlayer({ began() {}, place() {}, ended() {}, loading() {}, failed: fail })
  function previewNote(n) {
    stopTake()
    if (!n || !audibleTrackIds().includes(selectedTrack)) return notePlayer.stop()
    const t = track(), at = n.tick ?? insertionPoint().tick
    const note = { channel: n.channel ?? t.channel, pitch: n.pitch, velocity: n.velocity, tick: at, duration: n.duration ?? step() }
    const midi = noteMidi(timing, note, soundAt(t, n, at))
    notePlayer.play(() => midi, plainly, 0)
  }
  function previewChord(chord) {
    stopTake()
    const t = track()
    if (!t || !audibleTrackIds().includes(t.id)) return notePlayer.stop()
    const at = chord.tick ?? insertionPoint().tick
    const midi = chordMidi(timing, { ...chord, tick: at, channel: t.channel }, soundAt(t, t, at))
    notePlayer.play(() => midi, plainly, 0)
  }
  const loadingMessage = '바꾼 악기를 받고 있습니다. 그동안 앞의 소리로 이어집니다.'
  const playback = playbackPreparation()
  const player = bridge.createPlayer({
    began: () => enter('playing'),
    practice: status => practice.report(status),
    place: (at) => updateTime(at, true),
    ended: () => stop(),
    loading(count) {
      if (count && mode === 'playing') message(loadingMessage)
      else if (!count && ui.message.textContent === loadingMessage) message('')
    },
    failed(error, playing) {
      if (!playing) stop(false)
      fail(error)
    },
  })
  function enter(next) {
    const wasPlaying = mode === 'playing'
    mode = next
    ui.play.dataset.mode = mode
    if (wasPlaying && song) showSeek()
    if (!range && mode !== 'playing' && scoreCursor) {
      lastBar = null
      scoreCursor.hidden = true
    }
    writeLabel(ui.play, { idle: '재생', loading: '준비 취소', playing: '일시정지' }[mode])
    if (wasPlaying !== (mode === 'playing') && song && song.kind !== 'audio' && !disposed) drawNotation()
  }
  // What plays: the range that repeats, or the whole song.
  const played = () => loop ?? { startTick: 0, endTick: maxTick }
  // The page can stand before the range that repeats, or at the end, where nothing begins any more.
  const standing = () => clamp(tick, played().startTick, played().endTick - 1)
  function seek(value, follow = true, refresh = drawRoll, cursor = null) {
    pausedTick = null
    entry = cursor
    const page = first
    updateTime(value, follow)
    player.move(songMidi, wish(), standing())
    // updateTime already drew both editors if the roll turned a page.
    if (view === 'roll' && first !== page) return true
    if (picked.length) return false
    refresh()
    return true
  }
  function stop(reset = true) {
    pausedTick = null
    stopTake()
    player.stop()
    playback.cancel()
    practice.stopped()
    backing.position()
    made = null
    if (song && reset) {
      updateTime(0, true)
      // The original score went back to its start, wherever it was opened.
      if (view === 'source') openedAt = 0
      // Leaving playback already refreshes the entry controls in enter().
      if (mode !== 'playing' && !disposed) drawNotation()
    }
    enter('idle')
  }
  function bounds() {
    const a = Math.round(ui.loopA.valueAsNumber * song.ppq),
      b = Math.round(ui.loopB.valueAsNumber * song.ppq)
    if (!(a >= 0 && a < b && b <= maxTick))
      throw new Error('반복 범위는 곡 안에서 A보다 B가 뒤에 있어야 합니다.')
    return { startTick: a, endTick: b }
  }
  const isOn = (button) => button.getAttribute('aria-pressed') === 'true'
  // How the song is played.
  const wish = () => ({
    repeat: loop, ...practice.settings(loop), metronome: isOn(ui.metronome), countIn: isOn(ui.countIn),
  })
  // The music goes on as it is wanted now.
  const adjust = () => player.change(songMidi, wish())
  const practice = practiceControls(ui, {
    adjust, fail,
    start() {
      if (!song || busy || song.kind === 'audio' || inspecting) throw new Error('연습할 악보를 여세요.')
      const { startTick, endTick } = loop ?? range ?? played()
      if (endTick <= startTick) throw new Error('연습할 마디를 선택하세요.')
      stop(false)
      writeBounds({ startTick, endTick })
      setLoop({ startTick, endTick }, true)
      play()
    },
  })
  const backing = backingTrack(ui, {
    player, adjust, fail, state: () => ({ song, timing, tick, maxTick }),
    archive: async () => {
      const source = notationFile(song)
      const zip = await bridge.loadScoreArchive()
      return { engine: bridge.notationEngine, zip, source: decode(source.data) }
    },
  })
  // A and B follow what repeats, and until then the bars that are selected.
  function showLoop() {
    if (loop) writeBounds(loop)
    updateControl(ui.loop, { pressed: !!loop })
    ui.loopMenu.classList.toggle('is-on', !!loop)
    const bars = loop && selectionSpan(timing, loop.startTick, loop.endTick - 1, horizon())
    writeLabel(ui.loopNow, !loop ? '끔' : bars?.startTick === loop.startTick && bars.endTick === loop.endTick
      ? barsOf(bars) + '마디' : 'A–B')
  }
  function resetLoop() {
    places.clear()
    takes = null
    loop = null
    practice.reset()
    showLoop()
    ui.loopA.value = 0
    ui.loopB.value = song.meters[0].numerator * 4 / song.meters[0].denominator
  }
  function writeBounds({ startTick, endTick }) {
    ui.loopA.value = startTick / song.ppq
    ui.loopB.value = endTick / song.ppq
  }
  function setLoop(range, fromStart = false) {
    pausedTick = null
    const previous = loop?.endTick
    loop = range
    practice.loop(range)
    if ((range && range.endTick > maxTick) || (!range && previous === maxTick)) {
      made = null
      render()
    }
    let refreshed = false
    if (fromStart && range) {
      // A loop on the same page moves two overlays. Only the new-note
      // fields follow its start. Paging and clearing the entry still redraw.
      const t = track()
      const refresh = view === 'roll' && !entry && t ? () => drawInspector(t, null, writable()) : drawRoll
      refreshed = seek(range.startTick, true, refresh)
    } else adjust()
    roll.repeat(range)
    showLoop()
    updateArrangement()
    if (!refreshed) drawNotation()
  }
  function repeatSelection() {
    if (!range || busy) return
    const { startTick, endTick } = range
    if (loop?.startTick === startTick && loop.endTick === endTick) return setLoop(null)
    writeBounds(range)
    setLoop({ startTick, endTick }, true)
    if (mode === 'idle') play()
  }
  function sourceEdits() {
    return sourceEditsFor(song, draft)
  }
  function body() {
    if (song.kind === 'audio') return { id: song.id, revision: song.revision, audioEdit: draft.audioEdit }
    return scoreBody(song, draft)
  }
  function play() {
    if (!song || busy) return
    if (mode !== 'idle') {
      const paused = mode === 'playing' ? tick : null
      stop(false)
      pausedTick = paused
      return
    }
    stopTake()
    notePlayer.stop()
    // With nothing left to play it starts over.
    if (tick >= played().endTick) seek(played().startTick)
    enter('loading')
    const settings = wish()
    const resume = pausedTick === tick
    pausedTick = null
    player.play(songMidi, resume ? { ...settings, countIn: false } : settings, standing())
  }
  // When a soloed track is taken away, the others are heard again.
  const soloed = () => new Set(all().map((t) => t.id).filter((id) => solo.has(id)))
  function audibleTrackIds() {
    const alone = soloed()
    return all()
      .filter((t) => !mute.has(t.id) && (!alone.size || alone.has(t.id)))
      .map((t) => t.id)
  }
  async function prepareMidi(tracks = audibleTrackIds()) {
    validatePartRoutes(draft.parts, draft.tracks)
    // Leave the displayed notes, glyphs and selection in the editor. Only
    // the source and pending edits are needed to rebuild its MIDI tracks.
    const { kind, sheet, trackNames } = timing
    return playback.make({
      doc: { kind, trackNames, sheet: sheet && { clock: sheet.clock, endTick: sheet.endTick, staves: joinedStaves(sheet) } },
      source: song.midi, edits: sourceEdits(), parts: draft.parts, tracks,
      sounds: trackSounds(draft.tracks), lasts: maxTick,
    })
  }
  const songMidi = () => (made ??= prepareMidi())
  // The song that plays goes on as the edited one, without a break.
  function refreshSound() {
    made = null
    adjust()
  }
  let colors = studioPalette(host)
  const palette = () => colors
  const canAppendBar = () => view === 'score' && mode === 'idle' && writable() &&
    !song.id.startsWith('native-') && ['phrase', 'midi', 'dawproject'].includes(song.kind)
  // Keep the chosen TAB string even when the caret and playhead have
  // different jobs. A future bar is a place to write, not yet to play.
  function barCursor(at) {
    const note = lead() ?? insertionPoint()
    const string = view === 'score' ? entry?.string ?? (note.id && notation.stringOf(note.id)) : undefined
    return { tick: at, pitch: note.pitch, velocity: note.velocity, string, bar: true }
  }
  function focusBar(at) {
    const cursor = barCursor(at)
    picked = []
    if (at < maxTick) seek(at, true, drawRoll, cursor.string ? cursor : null)
    else {
      entry = cursor
      markRange(selectedTrack, at, at)
      drawRoll()
    }
  }
  // Both the timeline and the score address the whole song, including
  // bars beyond the rendered page. Keep one end fixed while extending.
  function rangeKey(id, direction, extend, byBar = false) {
    if (busy) return
    if (selectedTrack !== id) chooseTrack(id)
    const previous = byBar && range ? range : selectionBar(timing, rangeFocus ?? tick, horizon())
    if (!previous) return
    const target = direction > 0 ? previous.endTick : previous.startTick - 1
    if (target < 0) return
    // Open one empty measure for entry or paste. Leave playback, the
    // document length and undo history alone until there is an edit.
    if (target >= maxTick && !(byBar && target === maxTick && canAppendBar())) return
    const next = selectionBar(timing, target, Math.max(maxTick, target + 1))
    if (!next) return
    if (target >= maxTick) return focusBar(next.startTick)
    // Reveal an existing system before changing the selection colours
    // and controls. The score will follow a changed layout on resize.
    if (view === 'score') notation.show(next.startTick)
    if (byBar) {
      markRange(id, next.startTick, next.startTick)
      return focusBar(next.startTick)
    }
    picked = []
    entry = null
    markRange(id, extend ? rangeAnchor ?? previous.startTick : next.startTick, next.startTick)
    seek(next.startTick)
  }
  const arrangement = arrangementView(ui.tracks, ui.ruler, palette, {
    choose(id) {
      if (busy) return
      if (selectedTrack !== id) chooseTrack(id)
      else if (picked.length || entry) {
        picked = []
        entry = null
        drawRoll()
      }
    },
    beginRange(id, at) {
      if (busy) return
      if (id !== selectedTrack) {
        chooseTrack(id, at)
        updateTime(at, true)
        player.move(songMidi, wish(), standing())
        return
      }
      picked = []
      entry = null
      markRange(id, at, at)
      seek(at)
    },
    seek,
    range: (id, start, end) => { if (!busy) selectRange(id, start, end) },
    rangeMenu: proposals && openRangeMenu,
    menu(event, id, row, at) {
      if (busy || !song) return
      if (selectedTrack !== id) chooseTrack(id)
      if (at === undefined) pointed.open(event, 'track', { place: row })
      else openMenu(event, isMenuKey(event) ? undefined : { tick: at })
    },
    rangeKey,
    mix: (id, action) => {
      const set = action === 'mute' ? mute : solo
      if (set.has(id)) set.delete(id)
      else set.add(id)
      updateArrangement()
      refreshSound()
    },
  })
  const panel = trackPanel(ui, arrangement)
  const showTrack = trackChoice(ui, id => {
    if (busy) return
    chooseTrack(id)
    panel.followChoice()
  })
  const sourceViewport = originalViewport(ui.score)
  const rows = () => rollRows(octaves)
  const centered = pitch => clamp(pitch + octaves * 6, rows() - 1, 127)
  ui.zoom.title = 'Alt + 휠 확대·축소 · Shift + 휠 가로 이동 · F 선택 위치 · Shift + 방향키 길이·옥타브'
  const roll = pianoRoll(ui.roll, palette, {
    zoom: zoomRoll,
    inspect: inspectNote,
    zoomKeys() {
      const pitch = lead()?.pitch ?? entry?.pitch ?? high - octaves * 6
      octaves = octaves === 2 ? 1 : 2
      high = centered(pitch)
      roll.viewport(first, high, span(), octaves)
      roll.focus()
      if (octaves === 1) roll.reveal()
    },
    page: direction => panRoll(direction * span()),
    pan: panRoll,
    reveal() {
      if (roll.dragging()) return
      const at = lead() ?? entry
      show(at?.tick ?? tick, at?.pitch ?? high)
      roll.viewport(first, high, span())
      revealRoll()
    },
    interrupted: reason => message(notices(reason === 'layout'
      ? '건반 위치나 크기가 바뀌어 끌기를 취소했습니다.' : '편집할 음표나 구간이 바뀌어 끌기를 취소했습니다.')),
    add: note => editFromRoll(() => addNote(note)),
    pick(ids, audition) {
      if (busy) return
      if (!ids.length) return clearSelection()
      picked = ids
      entry = null
      markPickedBars()
      drawRoll()
      if (audition) previewNote(lead())
    },
    pickAll() {
      if (busy || !track()) return
      picked = track().notes.map((n) => n.id)
      entry = null
      markPickedBars()
      drawRoll()
    },
    seek(value) {
      if (busy) return
      picked = []
      const at = Math.min(value, Math.max(0, maxTick - 1))
      markRange(selectedTrack, at, at)
      seek(value)
    },
    loop(next) {
      if (busy) return
      if (!next) return message('곡 안에서 눈금자를 한 칸 이상 끌어 주세요.')
      writeBounds(next)
      setLoop(next, true)
    },
    move(by) {
      if (busy || !track() || !writable()) return
      if (picked.length) return changeBy(by)
      const at = insertionPoint()
      placeEntry(Math.max(0, at.tick + (by.tick ?? 0)), clamp(at.pitch + (by.pitch ?? 0), 0, 127), at.velocity)
    },
    change(by, dragged) {
      if (busy || !picked.length) return
      // A longer note makes room for itself. The other changes stay where there is room.
      const reason = !writable() ? 'read_only'
        : by.duration ? editFromRoll(() => resizeNotes(ticks => Math.max(Math.min(ticks, step()), ticks + by.duration))) : changeBy(by)
      const outcome = reason === 'draft_changed' ? 'ok' : reason === 'invalid_edit' ? 'error' : 'ignored'
      if (dragged) diagnostic('note_drag', outcome, reason)
    },
    enter: () => ui.insert.click(),
    menu: openMenu,
    rest: () => editFromRoll(enterRest),
    tie: () => editFromRoll(tieNotes),
    quantize: () => editFromRoll(quantizeNotes),
    remove: () => editFromRoll(removeNotes),
    copy: copySelection,
    cut: () => editFromRoll(cutSelection),
    paste: () => editFromRoll(() => pasteNotes()),
    repeat: duplicateSelection,
    key: (pitch) => {
      if (busy || !track()) return
      const at = insertionPoint()
      placeEntry(at.tick, pitch, at.velocity)
      previewNote({ pitch, velocity: at.velocity })
    },
  })
  const notation = scoreWorkspace(ui, { ...bridge, arrangements, active }, {
    message,
    manageAccess: accessPanel?.open,
    questionRange() {
      if (picked.length && markPickedBars()) drawNotation()
    },
    async saveScore(input) {
      await saveByKey(input)
      if (dirty()) return ui.message.textContent || '곡을 저장하지 못했습니다. 질문은 초안으로 남아 있습니다.'
    },
    returnToEditor() {
      if (view === 'roll') roll.focus()
      else (view === 'score' ? ui.paper : ui.score).focus({ preventScroll: true })
      const panel = view === 'source' ? ui.score : ui.editor
      panel.scrollIntoView?.({ block: 'nearest' })
    },
    inspect: inspectNote,
    command: name => name === 'insert' ? ui.insert.click()
      : editFromRoll({ rest: enterRest, tie: tieNotes, quantize: quantizeNotes, again: repeatBeat, room: insertBeat,
        slide: () => joinNext('slide'), hammer: () => joinNext('hammer'),
        delete: () => picked.length ? removeNotes() : removeHere(), deleteBefore: () => picked.length ? removeNotes() : removeBefore(),
        close: () => removeBeat(), closeBefore: () => removeBeat(!picked.length) }[name]),
    copy: copySelection,
    cut: () => editFromRoll(cutSelection),
    paste: () => editFromRoll(() => pasteNotes()),
    pasteBetween: () => editFromRoll(() => pasteBars(true)),
    jumpCopy,
    compare: () => editFromRoll(compareBars),
    repeat: duplicateSelection,
    resize(ids, by) {
      if (busy || !track() || sourceOnly()) return
      picked = ids
      const result = editFromRoll(() => resizeNotes(ticks => Math.max(Math.min(ticks, step()), ticks + by)))
      if (result !== 'draft_changed') drawRoll()
    },
    lengthen: name => editFromRoll(() => {
      if (!picked.length) return chooseLength(name)
      const result = resizeNotes(ticks => lengthSteps[name](song.ppq, ticks))
      if (result === 'unchanged') message('이 음은 64분음표보다 짧게 줄일 수 없습니다.')
    }),
    editBar() {
      if (busy || entry?.bar) return
      if (picked.length) markPickedBars()
      else if (!range) markRange(selectedTrack, tick, tick)
      if (!range) return
      focusBar(range.startTick)
    },
    moveKey(semitones) {
      if (busy || !range || !semitones) return
      const changed = inAnotherKey(draft, range, semitones, writableTrack, activeKeys(timing, draft.sheet?.sections ?? []))
      replaceBars({ draft: changed }, range)
    },
    setKey(key, toEnd) {
      if (busy || !range) return
      const bars = toEnd ? { ...range, endTick: Math.max(range.endTick, songEnd) } : range
      const sheet = withKey(draft.sheet ?? emptySheet, bars, key)
      commit({ ...draft, sheet: { ...sheet, endTick: Math.max(sheet.endTick, bars.endTick) } })
    },
    keepers: signal => projectKeepers(bridge.keeperAccess, song.id, signal).then(names => [...names]),
    async vary(request) {
      const from = document.activeElement
      await requestVariation(request, {
        target: () => active() && !busy && !inspecting && song && song.kind !== 'audio'
          ? noteTarget(song, track(), range) : null,
        dirty: () => dirty() || pendingValues(),
        save,
        access: bridge.keeperAccess,
        revision: (id, signal) => bridge.command({ op: 'revision', id }, signal),
        ask: input => proposals.ask(input),
      }, bridge.signal)
      if (active() && document.activeElement === from) ui.arrangePanel.querySelector('summary').focus()
    },
    focus() { if (view === 'score') ui.paper.focus({ preventScroll: true }) },
    menu: openMenu,
    extend: direction => rangeKey(selectedTrack, direction, true),
    arrange: (text, invited) => proposals?.open(text, invited),
    clearSelection,
    pickAt({ ids, startTick, tick: at }) {
      if (busy) return
      picked = ids
      entry = null
      markRange(selectedTrack, startTick, startTick)
      updateTime(at)
      player.move(songMidi, wish(), standing())
      drawRoll()
      if (ids.length) previewNote(lead())
    },
    selectRange: (from, to) => {
      picked = []
      entry = null
      markRange(selectedTrack, from, to)
      drawRoll()
    },
    seek: at => { picked = []; seek(at) },
    select(ids) {
      if (busy) return
      if (!ids.length) return clearSelection()
      picked = ids
      entry = null
      markPickedBars()
      drawRoll()
      if (ids.length) previewNote(lead())
    },
    selectBeats(ids) {
      if (busy) return
      picked = ids
      entry = null
      markRange(selectedTrack, noteById(track().notes, ids[0]).tick, lead().tick)
      drawRoll()
    },
    preview: note => previewNote({ velocity: insertionPoint().velocity, ...note }),
    listenScale(pitches) {
      const t = track()
      if (!t || !audibleTrackIds().includes(t.id)) return message('음계를 들을 트랙의 음소거와 솔로를 확인하세요.')
      const { tick, velocity } = insertionPoint()
      const bytes = scaleMidi(timing, { pitches, channel: t.channel, tick, velocity }, soundAt(t, t, tick))
      samples.listen(() => bytes, '음계 듣는 중')
    },
    transition({ tick, pitch }) {
      if (busy || !writable()) return
      const song = timing, snapshot = draft, t = track(), mix = audibleTrackIds()
      const note = newNote(t, { tick, pitch, duration: step(), velocity: insertionPoint().velocity })
      samples.listen(() => transitionMidi(song, snapshot, t, note, mix), '앞 마디와 ' + pitchName(pitch) + ' 이어 듣는 중')
    },
    compareHere() {
      const song = timing, snapshot = draft, passage = range, id = selectedTrack
      samples.listen(() => passageMidi(song, snapshot, passage, [id]), 'A · 선택 트랙의 현재 구간 듣는 중')
    },
    compareThere(reference, { firstTick, lastTick, endTick, trackId }) {
      samples.listen(() => passageMidi(reference, reference, { startTick: firstTick, lastAttackTick: lastTick, endTick }, [trackId]),
        'B · ' + reference.title + '의 비슷한 구간 듣는 중')
    },
    stopSample: samples.stop,
    practice: {
      quiet() { stop(false); notePlayer.stop() },
      began: () => lesson.did('practise'),
      preview: note => previewNote({ velocity: insertionPoint().velocity, ...note }),
      sound: () => soundAt(track(), track(), insertionPoint().tick),
      fail,
    },
    place: note => placeEntry(note.tick, note.pitch, insertionPoint().velocity, note.string),
    insert(note) {
      if (busy || !track() || sourceOnly()) return false
      try {
        const prior = draft
        addNote({ tick: note.tick, pitch: note.pitch, duration: step(), velocity: insertionPoint().velocity },
          { fromScore: true, string: note.string })
        return prior !== draft
      } catch (error) { fail(error); return false }
    },
    move(ids, by) {
      if (busy || !track() || sourceOnly()) return false
      const previous = picked
      picked = ids
      const move = shifted(pickedNotes(), by, step())
      const finger = by.string && ids.length === 1 ? { id: ids[0], string: by.string } : null
      try {
        if (finger && song.id.startsWith('native-')) throw new Error('편집용 MIDI 사본에서 연주할 줄을 지정하세요.')
        const result = applyChanges(pickedNotes().map(note => [note, move(note)]), finger)
        if (result === 'draft_changed' && lead()) selectRange(selectedTrack, lead().tick, lead().tick)
        else drawRoll()
        return result !== 'invalid_edit'
      } catch (error) { picked = previous; fail(error); drawRoll(); return false }
    },
    rhythm(index) {
      ui.snap.selectedIndex = index
      configureRhythm()
      drawRoll()
      if (picked.length) editFromRoll(() => resizeNotes(() => step()))
      ui.paper.focus({ preventScroll: true })
    },
    go(direction) {
      rangeKey(selectedTrack, direction, false, true)
      if (view === 'score' && document.activeElement !== ui.paper) ui.paper.focus({ preventScroll: true })
    },
    loop: repeatSelection,
    pick() {
      if (!range) return
      picked = notesIn(track(), range).map(n => n.id)
      entry = null
      drawRoll()
    },
    bars: editWholeBars,
    transform(kind, amount) {
      if (busy || sourceOnly() || (!range && !picked.length)) return
      const notes = picked.length ? pickedNotes() : notesIn(track(), range)
      const pairs = transformed(notes, kind, amount)
      const before = { picked, entry }
      picked = notes.map(note => note.id)
      entry = null
      try {
        if (applyChanges(pairs) !== 'draft_changed') drawRoll()
      } catch (error) {
        picked = before.picked
        entry = before.entry
        throw error
      }
    },
    tune(instrument) {
      if (busy) return
      const next = retuned(draft, track(), instrument)
      entry = null
      commit(next)
      message(notices())
    },
    setSection(choice) {
      if (busy || !range) return
      const sheet = withSection(draft.sheet ?? emptySheet, range, choice)
      const endTick = choice ? Math.max(sheet.endTick, range.endTick) : sheet.endTick
      commit({ ...draft, sheet: { ...sheet, endTick } })
    },
    rename(name) {
      const t = track()
      if (!name) throw new Error('트랙 이름을 입력하세요.')
      if (!draft.parts.includes(t) || name === t.name) return
      mutate(next => { next.parts[next.parts.indexOf(t)] = { ...t, name } })
    },
    drop() {
      const t = track()
      if (!draft.parts.includes(t) || song.kind === 'phrase' && draft.parts.length === 1) return
      picked = []
      entry = null
      mutate(next => { next.parts = next.parts.filter(item => item !== t) })
    },
    clone: duplicateTrack,
    convert: editableCopy,
  })
  const printing = mountScorePrint(ui.printHost, () => ({
    song: timing, tracks: all(), track: track(), range, horizon: writtenEnd(timing, draft), profile: ui.profile.value,
  }), bridge.scoreFontUrl)
  const inputs = instrumentInput(ui.inputTools, { preview: previewNote, previewChord, insertChord })
  const lesson = scoreLesson(ui.lesson, ui.document, { closed() {
    // Anything that plays was started in the practice score, by a step or beside it.
    stop(false)
    ui.paper.focus({ preventScroll: true })
  } })
  function canTie() {
    const t = track(), n = lead()
    return !!n && !(picked.length === 1 && repeatsAtEnd(t, n) && !tieTarget(draft, t, n))
  }
  // The note value that a length is written with. Dots and triplets belong to that value.
  const writtenAs = duration => [...ui.snap.options].findIndex(({ value }) =>
    [...ui.feel.options].some(feel => rhythmTicks(song.ppq, Number(value), feel.value) === duration))
  // Of what is picked, or else of what goes in next.
  function writtenLength() {
    const notes = pickedNotes()
    if (!notes.length) return ui.snap.selectedIndex
    return notes.every(note => note.duration === notes[0].duration) ? writtenAs(notes[0].duration) : -1
  }
  function drawNotation() {
    if (!song || song.kind === 'audio' || inspecting || !track()) return
    const state = { song: timing, draft, track: track(), tracks: all(), view, range, rangeAnchor, loop, dirty: dirty(), songEnd, horizon: horizon(),
      copied: clipboard?.kind, takes, canTie: canTie(), lengthIndex: writtenLength(),
      canVary: !!(proposals && bridge.keeperAccess) && !song.id.startsWith('native-'),
      writable: writable(), canAppendBar: canAppendBar() && range?.endTick === maxTick,
      busy, picked: new Set(picked), entry, step: step(), tick, playing: mode === 'playing',
      profile: ui.profile.value, scale: Number(ui.paperZoom.value),
      isPart: draft.parts.includes(track()), lastPart: song.kind === 'phrase' && draft.parts.length === 1 }
    const nothing = !picked.length && !range, locked = busy || !state.writable
    if (view !== 'source') state.jump = places.next(selectedTrack, range, picked)
    updateControl(ui.copyNotes, { disabled: busy || nothing })
    updateControl(ui.cutNotes, { disabled: locked || nothing })
    updateControl(ui.pasteNotes, { disabled: locked || !clipboard })
    updateControl(ui.delete, { disabled: locked || !picked.length })
    updateControl(ui.copyTracks, { hidden: !!picked.length || !range || state.tracks.length < 2 })
    notation.draw(state)
    drawTakeButtons(takes, takes && barsOf(takes.range), busy)
    inputs.update(state)
    lesson.update({ ...state, undone: future.length })
  }
  function duplicateTrack() {
    const t = track(), notes = [], strings = stringsFor(draft.sheet, t), joins = joinsFor(draft.sheet, t)
    const copied = new Map(), copiedJoins = new Map()
    for (const note of t.notes) {
      if (!note.duration) throw new Error('길이가 0인 음은 새 파트에 복제할 수 없습니다.')
      const id = crypto.randomUUID()
      notes.push({ id, tick: note.tick, pitch: note.pitch, duration: note.duration, velocity: note.velocity })
      if (strings.has(note.id)) copied.set(id, strings.get(note.id))
      if (joins.has(note.id)) copiedJoins.set(id, joins.get(note.id))
    }
    const sound = soundAt(t, t, 0)
    const part = { id: crypto.randomUUID(), name: t.name + ' (사본)', notes,
      ...newPartSound(draft, t.channel === 9, sound.program), ...sound }
    if (lacksChannel(song, draft.parts, part)) throw new Error('새 파트에 쓸 MIDI 채널이 없습니다.')
    const next = { ...draft, parts: [...draft.parts, part] }
    validatePartRoutes(next.parts, next.tracks)
    if (draft.sheet?.staves.some(s => s.id === t.id))
      next.sheet = withStaff(draft.sheet, part, instrumentFor(draft.sheet, t), copied, copiedJoins)
    commit(next)
    chooseTrack(part.id)
    message(notices('음표와 시작할 때의 악기 설정을 복제했습니다.'))
  }
  function editableCopy() {
    if (busy || !song) return
    return operation(async () => {
      if (song.kind === 'gp') {
        const index = track()?.index, id = selectedTrack, passage = range
        await open({ op: 'save-as', ...body(), format: 'midi', title: song.title + ' (편집용)' })
        if (!active()) return
        view = 'score'
        const selected = index === undefined ? draft.parts.find(p => p.id === id) : draft.tracks.find(t => t.index === index)
        chooseTrack(selected?.id ?? all()[0]?.id)
        if (passage && track()) {
          selectRange(selectedTrack, passage.startTick, passage.endTick - 1)
          seek(passage.startTick)
        }
        message('Guitar Pro 원본을 남기고 편집용 사본을 열었습니다. 줄과 프렛이 일치하는 음은 원래 운지를 사용합니다.')
        return
      }
      const result = await bridge.command({ op: 'export', ...body(), format: 'midi', audibleTracks: all().map(t => t.id) })
      if (!active()) return
      await open({ op: 'import', name: result.name, data: result.data })
      if (!active()) return
      view = 'score'
      render()
      message('MIDI 연주를 새 곡으로 열었습니다. 원본은 프로젝트에 남습니다. 줄 배치는 음높이에서 계산합니다.')
    })
  }
  function mutate(fn) {
    if (busy) return
    const next = { ...draft, tracks: [...draft.tracks], parts: [...draft.parts] }
    fn(next)
    commit(next)
  }
  // Follow the note across a page or octave boundary on both edit and undo.
  // A mixer or notation change should leave a manually scrolled view alone.
  function applyDraft(next) {
    const editingRoll = !next.audioEdit && view === 'roll' && picked.length > 0
    const before = editingRoll && lead()
    const notes = editingRoll && track()?.notes
    draft = next
    const after = editingRoll && lead()
    if (after && (before?.tick !== after.tick || before?.pitch !== after.pitch))
      show(after.tick, after.pitch)
    if (after && notes !== track()?.notes) {
      // render() will derive the new bars from these ticks after recalculating
      // the length of the song. A move can extend the song beyond its old end.
      const { start, last } = pickedSpan()
      rangeAnchor = start
      rangeFocus = last
    }
    render()
  }
  function inKeyToTheEnd(next) {
    const sections = next.sheet?.sections
    if (!sections || sections !== draft.sheet?.sections) return next
    const kept = keyOnward(sections, songEnd, writtenEnd(scoreSong(song, next), next))
    return kept === sections ? next : { ...next, sheet: { ...next.sheet, sections: kept } }
  }
  const settled = next => next.audioEdit ? next : inKeyToTheEnd(keptNotation(next))
  function commit(next, edit) { takeStep(settled(next), stepHere(edit)) }
  function stepHere(edit) {
    const step = stepTo(draft, edit)
    return takes?.marks(step) ?? step
  }
  function takeStep(state, step = stepHere()) {
    stopTake()
    if (step) past.push(step)
    future = []
    takes?.edited()
    applyDraft(state)
    if (song.kind !== 'audio') refreshSound()
  }
  // The bars that are compared, and the step that the last changes of version made.
  let takes = null, switched = null
  const drawTakeButtons = takeButtons(ui.takes, {
    choose: name => editFromRoll(() => chooseTake(name)),
    end: endTakes,
    focus: focusEditor,
    select() {
      if (busy) return
      selectCompared()
      drawRoll()
    },
  })
  function focusEditor() {
    if (view === 'score') ui.paper.focus({ preventScroll: true })
    else if (view === 'roll') roll.focus()
  }
  // A musician may have left the comparison to copy another passage.
  // Bring the paste and question targets back without seeking playback.
  function selectCompared() {
    const { startTick, endTick } = takes.range
    const cursor = barCursor(startTick)
    if (view === 'score' && !isOver(range, takes.range)) notation.show(startTick)
    if (view === 'roll') show(startTick, cursor.pitch)
    picked = []
    entry = cursor
    markRange(selectedTrack, startTick, endTick - 1)
  }
  const isOver = (span, { startTick, endTick }) => span?.startTick === startTick && span.endTick === endTick
  function startTakes(bars, copy) {
    takes = barTakes(bars, draft, { past: past.length, future: future.length, loop })
    if (copy) takes.choose(copy, draft, draft)
    switched = null
    if (!isOver(loop, bars)) setLoop({ startTick: bars.startTick, endTick: bars.endTick }, tick < bars.startTick || tick >= bars.endTick)
    drawRoll()
  }
  function compareBars(copy) {
    if (busy || takes || !track() || !writable() || !commitPending()) return
    if (picked.length) markPickedBars()
    if (!range || range.endTick > songEnd) return message('곡에 있는 마디를 골라 비교하세요.')
    startTakes(range, copy)
    if (copy) {
      focusEditor()
      message(notices('원본은 A에 두었습니다. B에서 고친 뒤 A와 B로 바꿔 듣고 K로 물어보세요.'))
      return
    }
    ui.takes.querySelector('[data-take=A]').focus({ preventScroll: true })
    message(notices('지금 모습이 A입니다. B를 누르면 복사되니, 고친 뒤 A와 B를 눌러 바꿔 들으세요.'))
  }
  // The song goes on from the same beat with the other version.
  function chooseTake(name) {
    if (!takes || busy || !commitPending()) return
    const there = takes.has(name), left = draft, next = takes.from(name, left)
    if (next === left) {
      if (!isOver(range, takes.range)) selectCompared()
      takes.choose(name, left, left)
      drawRoll()
    } else {
      const state = takes.holds(next) ? next : settled(next)
      if (song.midi) checkedDraft(song, state)
      // Going back and forth is one step to undo, and none once the song is as before it.
      const again = switched?.to === left, from = again ? switched.from : left, isBack = state === from
      const step = again ? null : stepHere()
      selectCompared()
      takes.choose(name, left, state)
      if (isBack) past.pop()
      takeStep(state, step)
      switched = isBack ? null : { from, to: state }
    }
    if (!ui.notice.classList.contains('is-error')) message(notices())
    if (there && mode === 'idle') play()
  }
  // The versions change with a save as the steps to undo do.
  function changeSteps(change, state) {
    const versions = takes?.states().map(state => stepTo(state)) ?? [], before = [...past, ...future]
    ;({ past, future } = change({ past: [...versions, ...past], future }))
    const states = past.splice(0, versions.length).map(step => step())
    takes?.saved(states, state, before, [...past, ...future])
  }
  // What is in the song stays there. The loop goes back to what it was.
  function endTakes() {
    if (!takes || busy) return
    const { loop: before, range: bars } = takes
    const moveFocus = ui.takes.contains(document.activeElement)
    takes = switched = null
    if (isOver(loop, bars) && !isOver(before, bars)) setLoop(before)
    drawRoll()
    if (moveFocus) focusEditor()
    message(notices())
  }
  function sourceOnly() {
    if (writable()) return false
    message('원본 악보 트랙입니다. 파트를 추가해 음표를 입력하거나 붙여 넣으세요.')
    return true
  }
  function setNotes(notes, { tie, positions = [] } = {}) {
    const t = track()
    mutate((next) => {
      const items = draft.parts.includes(t) ? next.parts : next.tracks
      items[items.indexOf(t)] = { ...t, notes }
      if (positions.length) next.sheet = fingering(next, { ...t, notes }, positions).sheet
      if (tie && items === next.tracks)
        next.sourceTie = { tracks: next.tracks, edits: sourceEdits().concat(tie) }
      // Moving a saved attack or release preserves its event order, even
      // around a same-tick port switch on a different release track.
      if (items === next.tracks && song.midi && items.some(track => track.ports?.length))
        checkedDraft(song, next)
    })
  }
  function setSound(field, value) {
    const t = track()
    if (busy || !t) return
    const own = draft.parts.includes(t), { [field]: before, ...rest } = soundOf(t)
    // A track of the source plays as its file says where nothing is changed.
    const next = own || value !== neutralSound[field] ? value : undefined
    if (next === before) return
    const sound = next === undefined ? rest : { ...rest, [field]: next }
    if (own && partLane(sound) !== partLane(t)
        && editOverlaps({ ...draft, parts: draft.parts.map((part) => (part === t ? sound : part)) }, sound, sound.notes.map((n) => [undefined, n]))) {
      drawSound()
      message('원본 드럼 킷을 쓰는 다른 트랙과 같은 자리에 같은 음이 있어 악기를 바꾸지 않았습니다. 그 음을 먼저 옮기거나 지우세요.')
      return
    }
    message(notices())
    mutate((changed) => {
      const items = own ? changed.parts : changed.tracks
      const { sound: _, ...plain } = t
      items[items.indexOf(t)] = own ? sound : { ...plain, ...(Object.keys(sound).length ? { sound } : {}) }
    })
    // While the song plays, the change is heard in it.
    if (mode === 'idle') previewNote(lead() ?? track().notes[0] ?? { pitch: 60, velocity: 96 })
  }
  let menu
  function drawSound() {
    const t = track()
    if (!t) return
    const { program, level = neutralSound.level, pan = neutralSound.pan } = soundOf(t), drums = t.channel === 9
    const unset = !draft.parts.includes(t) ? '원본 · ' + instrumentName(t.program ?? 0, drums)
      : drums && draft.tracks.some(({ channel, channels = [channel] }) => channels.includes(9)) ? '원본 드럼 킷'
        : program === undefined ? instrumentName(0, drums) : undefined
    const shown = JSON.stringify([drums, unset, drums && program])
    if (menu !== shown) {
      menu = shown
      ui.program.replaceChildren(...instrumentOptions(drums, unset, program))
    }
    if (ui.program.value !== String(program ?? '')) ui.program.value = String(program ?? '')
    if (ui.level.value !== String(level)) ui.level.value = String(level)
    if (ui.pan.value !== String(pan)) ui.pan.value = String(pan)
    // Says why nothing is heard, also where the volume is put away.
    ui.levelLabel.classList.toggle('is-on', level === 0)
    drawSoundText()
    for (const control of [ui.program, ui.level, ui.pan]) updateControl(control, { disabled: busy })
  }
  function drawSoundText() {
    const side = Number(ui.pan.value) - neutralSound.pan
    writeLabel(ui.levelText, ui.level.value)
    writeLabel(ui.panText, side === 0 ? '가운데' : (side < 0 ? '왼쪽 ' : '오른쪽 ') + Math.abs(side))
  }
  function insertionPoint() {
    return entry ?? { tick, pitch: Math.min(high, 60), velocity: 96 }
  }
  function show(at, pitch) {
    const page = song.ppq * span()
    if (at < first || at >= first + page) first = Math.floor(at / page) * page
    if (pitch > high || pitch <= high - rows()) high = centered(pitch)
  }
  function addressable(at) {
    if (view !== 'score' || selectionBar(timing, at, Math.max(maxTick, at + 1))) return true
    message('이 마디는 악보에서 가리킬 수 없습니다. 피아노 롤에서 편집하세요.')
    return false
  }
  // After a note was written the cursor stands behind it. What the keys do next is about that
  // note, also when another one is already waiting at the cursor.
  function placeEntry(at, pitch, velocity, string, isBehind = false) {
    if (!addressable(at)) return
    picked = []
    entry = { tick: at, pitch, velocity, isBehind, ...(string !== undefined && { string }) }
    followEntry()
    drawRoll()
  }
  function followEntry() {
    show(entry.tick, entry.pitch)
    // A fret at the bar line can advance the caret into the next measure.
    // Copy and extend still address the measure that was just written.
    const focus = entry.writtenTick ?? entry.tick
    if (!range || focus < range.startTick || focus >= range.endTick) return markRange(selectedTrack, focus, focus)
  }
  function enterRest() {
    if (busy || !track() || !writable()) return
    const n = lead()
    const at = n ?? insertionPoint()
    const string = n ? notation.stringOf(n.id) : at.string
    const next = at.tick + (n?.duration ?? step())
    if (!addressable(next)) return
    if (n) removeNotes()
    placeEntry(next, at.pitch, at.velocity, string)
  }
  function tieNotes() {
    if (busy || !track() || !writable()) return
    const t = track(), [first, second] = pickedNotes().sort((a, b) => a.tick - b.tick)
    const target = first && tieTarget(draft, t, first)
    const n = picked.length === 1 || target && picked.length === 2 && target === second ? first : undefined
    const next = n && target
    if (!next) {
      if (!picked.length) return holdToCursor()
      if (n && repeatsAtEnd(t, n)) message('같은 높이의 다음 음이 다른 음과 겹치지 않아야 붙임줄을 쓸 수 있습니다.')
      else if (picked.length) resizeNotes((ticks, note) => untilNextBeat(note, at => beatAt(timing, at)))
      return
    }
    message(notices())
    const joined = { ...n, duration: n.duration + next.duration, release: next.release, off: next.off }
    setNotes(t.notes.filter((other) => other !== next).map((other) => (other === n ? joined : other)),
      { tie: { kind: 'tie', id: n.id, nextId: next.id } })
    previewNote(joined)
  }
  // The beat that ends at the cursor lasts one step longer, also over a bar line.
  function holdToCursor() {
    const here = cursor(), until = here.tick + step()
    const held = struckBefore(track().notes, here.tick).filter(note => note.tick + note.duration === here.tick)
    if (!held.length) return message('커서 바로 앞에서 끝나는 음이 없습니다. 이을 음을 고르세요.')
    if (!addressable(until)) return
    picked = held.map(note => note.id)
    // A note that is struck again at the cursor joins the one before it.
    if (held.length === 1 && tieTarget(draft, track(), held[0])) {
      entry = null
      return tieNotes()
    }
    let made
    try { made = resizeNotes((ticks, note) => until - note.tick) === 'draft_changed' }
    finally { if (!made) picked = [] }
    if (made) placeEntry(until, here.pitch, here.velocity, here.string, true)
  }
  function repeatsAtEnd(t, n) {
    const end = n.tick + n.duration
    return noteCandidates(t.notes, end, end).some(other => other.pitch === n.pitch && other.tick === end)
  }
  const newNote = (t, n, within = draft) => (within.parts.includes(t)
    ? { ...n, id: crypto.randomUUID() }
    : { ...n, id: 'new:' + crypto.randomUUID(), channel: t.channel, port: portAt(t, n.tick) })
  function insertChord({ tick, duration, notes }) {
    if (busy || !track() || !writable() || mode !== 'idle' || !notes.length) return false
    if (!addressable(tick)) return false
    const t = track(), problem = stepPortProblem(t, tick, duration)
    if (problem) throw new Error(problem)
    if (duration <= 0 || !Number.isSafeInteger(tick + duration)) throw new Error('입력할 음가를 확인하세요.')
    const added = notes.map(({ pitch, velocity }) => newNote(t, { pitch, velocity, tick, duration }))
    if (editOverlaps(draft, t, added.map(n => [undefined, n])))
      throw new Error('같은 음이 겹쳐 화음을 넣지 않았습니다. 시작 박을 옮기세요.')
    const positions = notes.flatMap(({ string }, i) => string ? [{ string, id: added[i].id }] : [])
    setNotes([...t.notes, ...added], { positions })
    const last = notes.at(-1)
    placeEntry(tick + duration, last.pitch, last.velocity, last.string, true)
    return true
  }
  function addNote(n, { advance = false, fromScore = false, string } = {}) {
    if (busy || sourceOnly() || !addressable(n.tick)) return
    const t = track()
    const selectedNote = lead()
    // A source note can start just before a same-tick MIDI Port change. Step
    // past the selected note itself when the inspector still addresses it.
    const onSelection = advance && selectedNote?.tick === n.tick && selectedNote.pitch === n.pitch
    const routePort = onSelection ? selectedNote.port ?? 0 : portAt(t, n.tick)
    const space = stepOccupancy(draft, t, { ...n, channel: t.channel, port: routePort })
    if (space.kind === 'occupied') {
      if (advance) {
        message(notices())
        placeEntry(space.end, n.pitch, n.velocity, onSelection ? notation.stringOf(selectedNote.id) : string, true)
      } else message('이 위치에서 같은 음이 이미 재생됩니다.')
      return
    }
    if (space.kind === 'port') return message(space.reason)
    if (space.kind === 'overlap') {
      message('다음 음표와 겹칩니다. 음가를 줄이거나 시작 박을 옮기세요.')
      return
    }
    if (!Number.isSafeInteger(n.tick + n.duration)) {
      message('음표 끝이 MIDI 틱 범위를 벗어납니다.')
      return
    }
    message(notices())
    const added = newNote(t, n)
    const notes = [...t.notes, added], previous = { picked, entry }
    const finger = string && !song.id.startsWith('native-') ? { id: added.id, string } : null
    // A score keystroke leaves the next cell active. Rendering the note
    // as a temporary selection first would open and close its inspector.
    const after = n.tick + n.duration
    const stepOn = fromScore && addressable(after)
    picked = stepOn ? [] : [added.id]
    if (stepOn) entry = { tick: after, pitch: n.pitch, velocity: n.velocity, isBehind: true,
      ...(string !== undefined && { string, writtenTick: n.tick }) }
    try { setNotes(notes, { positions: finger ? [finger] : [] }) }
    catch (error) { picked = previous.picked; entry = previous.entry; throw error }
    if (stepOn) {
      if (followEntry()) drawNotation()
    } else if (advance) placeEntry(after, n.pitch, n.velocity, string, true)
    else entry = null
    previewNote(n)
  }
  // One edit of the picked notes, which either all change or stay as they are.
  function changeNotes(change) {
    if (busy || !track() || !writable()) return 'read_only'
    return applyChanges(pickedNotes().map((note) => [note, change(note)]))
  }
  // Gives the picked notes another length, and moves what cannot sound with them.
  function resizeNotes(lengthOf) {
    if (busy || !track() || !writable()) return 'read_only'
    const { changes, pushed } = lengthened(track().notes, pickedNotes(), note => lengthOf(note.duration, note), stringsFor(draft.sheet, track()))
    const result = applyChanges(changes)
    if (result === 'draft_changed' && pushed) message(notices('자리를 내려고 뒤에 있던 음 ' + pushed + '개를 함께 밀었습니다.'))
    return result
  }
  // A note not saved yet plays on the port in force where it is put.
  function onPort(t) {
    if (!draft.tracks.includes(t)) return note => note
    const saved = (draft.sourceTie?.tracks ?? song.tracks).find(({ id }) => id === t.id)
    return note => saved && noteById(saved.notes, note.id) ? note : { ...note, port: portAt(t, note.tick) }
  }
  function applyChanges(pairs, finger) {
    const t = track(), ported = onPort(t)
    const changes = pairs.filter(([note, next]) => fields.some((f) => next[f] !== note[f]))
      .map(([note, next]) => [note, ported(next)])
    if (!changes.length && !finger) return 'unchanged'
    if (!changes.every(([, n]) => Number.isSafeInteger(n.tick + n.duration))) {
      message('음표 끝이 MIDI 틱 범위를 벗어납니다.')
      return 'invalid_edit'
    }
    if (editOverlaps(draft, t, changes)) {
      message('같은 음과 겹칩니다. 음가를 줄이거나 시작 박을 옮기세요.')
      return 'invalid_edit'
    }
    message(notices())
    setNotes(replaceNoteValues(t.notes, changes), { positions: finger ? [finger] : [] })
    previewNote(lead())
    return 'draft_changed'
  }
  function editFromRoll(edit) {
    try { return edit() }
    catch (error) { fail(error); return 'invalid_edit' }
  }
  const changeBy = (by) => editFromRoll(() => changeNotes(shifted(pickedNotes(), by, step())))
  function applyValues() {
    const from = lead()
    if (!from || !writable()) return 'read_only'
    const to = values()
    // Notes keep their places to each other. A length or velocity is typed for all.
    const move = shifted(pickedNotes(), { tick: to.tick - from.tick, pitch: to.pitch - from.pitch }, step())
    const typed = Object.fromEntries(['duration', 'velocity'].filter((f) => ui[f].value !== '').map((f) => [f, to[f]]))
    // An accepted edit draws the new numbers before returning.
    propertyInput = undefined
    return changeNotes((n) => ({ ...move(n), ...typed }))
  }
  // The score keeps these fields folded until they are asked for. The roll always shows them.
  let inspectingNote = false
  function inspectNote() {
    if (busy) return
    if (!lead()) return message(notices('속성을 편집할 음표를 먼저 선택하세요.'))
    if (ui.apply.disabled) return message(notices('원본 트랙의 음표는 읽기 전용입니다.'))
    inspectingNote = view === 'score'
    showView()
    showSaveState(pendingValues())
    ui.pitch.focus({ preventScroll: true })
    ui.pitch.select()
    // The last edit may have left the row scrolled over to Apply or Cancel.
    ui.noteValues.scrollIntoView({ block: 'nearest', inline: inspectingNote ? 'nearest' : 'start' })
  }
  let propertyError
  function clearPropertyError() {
    if (propertyError && ui.message.textContent === propertyError) message(notices())
    propertyError = undefined
  }
  function commitProperties() {
    const previous = propertyInput
    const result = editFromRoll(applyValues)
    if (result === 'invalid_edit') propertyInput = previous
    propertyError = result === 'invalid_edit' ? ui.message.textContent : undefined
    if (result === 'unchanged') {
      drawRoll()
      updateProposalPanel()
    }
    return result === 'draft_changed' || result === 'unchanged'
  }
  function commitPending() {
    return !pendingValues() || commitProperties()
  }
  function finishProperties(cancel) {
    if (cancel) {
      clearPropertyError()
      propertyInput = undefined
      drawRoll()
      updateProposalPanel()
    } else if (!commitProperties()) return
    inspectingNote = false
    showView()
    showSaveState()
    if (view === 'score') {
      ui.paper.focus({ preventScroll: true })
      ui.paper.scrollIntoView({ block: 'nearest', inline: 'nearest' })
    } else {
      roll.focus()
      revealRoll()
    }
  }
  function revealRoll() {
    // The strip can already be visible with most of the keys above the
    // viewport. Bring the keys back first, then keep the readout in view.
    ui.roll.scrollIntoView({ block: 'nearest', inline: 'nearest' })
    roll.reveal()
  }
  // Takes notes away, moves them and adds others in one step. `ids` are picked from then on.
  function rewriteNotes(edits, { ids = picked, positions = [] } = {}) {
    const t = track(), ported = onPort(t), before = picked
    const changes = edits.map(([note, next]) => [note, note && next ? ported(next) : next])
    if (editOverlaps(draft, t, changes)) {
      message('같은 높이의 음과 겹칩니다. 앞뒤 음의 길이를 확인하세요.')
      return false
    }
    message(notices())
    const after = new Map(changes.filter(([note]) => note))
    picked = ids
    try {
      setNotes([...t.notes.flatMap(note => after.has(note) ? after.get(note) ?? [] : note),
        ...changes.filter(([note]) => !note).map(([, next]) => next)], { positions })
    } catch (error) { picked = before; throw error }
    return true
  }
  // Where the next note goes. A song that was stopped can stand between two ticks.
  function cursor() {
    const at = insertionPoint()
    return { ...at, tick: Math.round(at.tick) }
  }
  const barEndAt = at => selectionBar(timing, at, Math.max(maxTick, at + 1))?.endTick
  // What is picked, or under the cursor, or else was struck last, is struck again right after it or at
  // the cursor. It takes the place of what is there.
  function repeatBeat() {
    if (busy || !track() || sourceOnly()) return
    const t = track(), here = cursor(), chosen = pickedNotes()
    const under = chosen.length ? chosen : here.isBehind ? [] : struckAt(t.notes, here.tick)
    const notes = under.length ? under : struckBefore(t.notes, here.tick)
    if (!notes.length) return message('되풀이할 음이 앞에 없습니다. 음을 먼저 넣으세요.')
    const { startTick, endTick } = spanOf(notes), at = under.length ? endTick : here.tick, until = at + endTick - startTick
    if (!addressable(at)) return
    const strings = stringsFor(draft.sheet, t), joins = joinsFor(draft.sheet, t), positions = [], own = draft.tracks.includes(t)
    const added = notes.map(({ id, tick, duration, pitch, velocity, release }) => {
      const note = newNote(t, { tick: tick - startTick + at, duration, pitch, velocity, ...(own && release && { release }) })
      if (strings.has(id)) positions.push({ id: note.id, string: strings.get(id), join: joins.get(id) })
      return note
    })
    if (!rewriteNotes([...struckIn(t.notes, at, until).map(note => [note, undefined]), ...added.map(note => [undefined, note])],
      { ids: chosen.length ? added.map(note => note.id) : [], positions })) return
    if (chosen.length) {
      entry = null
      show(at, added[0].pitch)
      drawRoll()
    } else placeEntry(until, here.pitch, here.velocity, here.string, true)
    previewNote(added.at(-1))
  }
  // The cursor on the first picked note, for an edit that leaves it there.
  function firstPicked() {
    const [note] = pickedNotes().toSorted((a, b) => a.tick - b.tick)
    return note ? { tick: note.tick, pitch: note.pitch, velocity: note.velocity, string: notation.stringOf(note.id) } : cursor()
  }
  // Puts a rest before what is there, as long as the picked beat or else as one step.
  function insertBeat() {
    if (busy || !track() || sourceOnly()) return
    const { notes } = track(), here = firstPicked(), end = barEndAt(here.tick)
    if (end === undefined) return void addressable(here.tick)
    const length = picked.length ? beatFrom(notes, here.tick, end).endTick - here.tick : step()
    const changes = withRoom(notes, here.tick, length, end)
    if (!changes.length) return message('이 마디에는 여기부터 쉼표뿐이라 뒤로 밀 음이 없습니다.')
    if (!rewriteNotes(changes, { ids: [] })) return
    if (changes.some(([, note]) => note.tick >= end)) message(notices('이 마디에 다 들어가지 않는 음은 다음 마디로 밀었습니다.'))
    placeEntry(here.tick, here.pitch, here.velocity, here.string)
  }
  // Takes out the picked beats, the one at the cursor or the one before it, and closes up the bar.
  function removeBeat(before = false) {
    if (busy || !track() || sourceOnly()) return
    const { notes } = track(), here = firstPicked()
    const last = pickedNotes().reduce((latest, note) => Math.max(latest, note.tick), here.tick)
    const span = before ? beatUntil(notes, here.tick, step()) : { startTick: here.tick, endTick: beatFrom(notes, last, barEndAt(last)).endTick }
    if (span.startTick >= span.endTick) return
    const end = barEndAt(span.endTick - 1)
    if (end === undefined) return void addressable(span.startTick)
    const changes = withoutBeats(notes, span, end)
    if (changes.length && !rewriteNotes(changes, { ids: [] })) return
    placeEntry(span.startTick, here.pitch, here.velocity, here.string)
  }
  // The note that the cursor is on, or the whole beat when it is on none of them. A rest is left.
  function removeHere() {
    if (busy || !track() || sourceOnly()) return
    const { tick: at, pitch, string } = cursor(), struck = struckAt(track().notes, at)
    const pointed = struck.filter(note => string === undefined ? note.pitch === pitch : notation.stringOf(note.id) === string)
    const gone = pointed.length || string !== undefined ? pointed : struck
    if (gone.length) rewriteNotes(gone.map(note => [note, undefined]))
  }
  // Leaves a rest too, and goes back to where the beat began.
  function removeBefore() {
    if (busy || !track() || sourceOnly()) return
    const { notes } = track(), here = cursor(), { startTick, endTick } = beatUntil(notes, here.tick, step())
    if (startTick >= endTick) return
    const gone = struckIn(notes, startTick, endTick)
    if (gone.length && !rewriteNotes(gone.map(note => [note, undefined]))) return
    placeEntry(startTick, here.pitch, here.velocity, here.string)
  }
  const joinProblems = {
    elsewhere: '다음 음이 다른 줄에 있습니다. TAB에서 같은 줄로 옮긴 뒤(' + (onMac ? '⌥' : 'Alt+') + '↑↓) 누르세요.',
    between: '두 음 사이에 같은 줄을 쓰는 음이 있습니다. 그 음도 함께 고르거나 다른 줄로 옮기세요.',
    same: '다음 음의 높이가 같습니다. 그대로 이어서 울리려면 L을 누르세요.',
    unplaced: '지판에 놓을 수 없는 음입니다. 튜닝과 겹친 음을 확인하세요.',
  }
  // The picked beat, the one at the cursor or the one before it goes on to the next without a pick.
  function joinNext(kind) {
    if (busy || !track() || sourceOnly()) return
    const t = track(), here = cursor(), instrument = instrumentFor(draft.sheet, t)
    if (song.id.startsWith('native-')) return message('「편집용 MIDI 사본 만들기」로 연 곡에서 쓸 수 있습니다.')
    if (!keepsStrings(draft.sheet, t, instrument)) return message('슬라이드와 해머온은 기타나 베이스처럼 줄이 있는 트랙에서 씁니다.')
    const under = picked.length ? pickedNotes() : here.isBehind ? [] : struckAt(t.notes, here.tick)
    const chosen = under.length ? under : struckBefore(t.notes, here.tick)
    if (!chosen.length) return message('이을 음이 앞에 없습니다. 음을 먼저 넣으세요.')
    const strings = stringsFor(draft.sheet, t), { choices, positions, problem } = joining({ notes: t.notes, instrument, strings,
      fingers: fingersFor(t.notes, instrument, strings), joins: joinsFor(draft.sheet, t), ppq: song.ppq }, chosen, kind)
    if (problem) return message(joinProblems[problem])
    message(notices())
    mutate(next => { next.sheet = withJoins(fingering(next, t, positions), t, choices).sheet })
  }
  function quantizeNotes() {
    if (busy || !picked.length || sourceOnly()) return
    const { changes, stuck } = quantized(draft, track(), pickedNotes(), step())
    if (applyChanges(changes) !== 'invalid_edit' && stuck) message(stuck + '개 음은 옮길 자리에 같은 높이의 음이 있어 그대로 두었습니다.')
  }
  function removeNotes() {
    if (busy || !picked.length || sourceOnly()) return
    const removed = new Set(pickedNotes())
    const previous = picked
    picked = []
    try { setNotes(track().notes.filter((n) => !removed.has(n))) }
    catch (error) { picked = previous; throw error }
  }
  const clip = notes => phraseOf(notes, song.ppq, at => beatAt(timing, at), stringsFor(draft.sheet, track()), joinsFor(draft.sheet, track()))
  // Remember only the address. The selection can be restored even if
  // the clipboard is copied again or the notes have changed pitch.
  function copyPlace(whole = false) {
    const extent = picked.length && pickedSpan()
    const bars = extent ? selectionSpan(timing, extent.start, extent.last, horizon())
      : range ?? selectionSpan(timing, tick, tick, horizon())
    if (!bars) return null
    // A bar with no explicit TAB position keeps the instrument's default
    // string. A virtual bar also needs a cursor to keep it on the page.
    const cursor = !whole ? entry : entry?.string || bars.startTick >= maxTick ? barCursor(bars.startTick) : null
    return { track: selectedTrack, bars, ids: [...picked], cursor, reversed: rangeFocus < rangeAnchor,
      unwritten: bars.startTick >= maxTick }
  }
  function jumpCopy() {
    if (busy || !track() || view === 'source' || !notation.finishEntry() || !commitPending()) return
    const to = places.next(selectedTrack, range, picked)
    if (!to) return
    const lane = all().find(t => t.id === to.track)
    const beyond = to.unwritten && to.bars.startTick === maxTick && canAppendBar()
    const until = beyond ? maxTick + 1 : maxTick
    const place = resolvePlace(to, lane, timing, until)
    if (!place) return message('이동할 음표나 마디가 바뀌었습니다. 복사한 내용은 그대로입니다.')
    const { range: bars, note } = place
    const { startTick, endTick } = bars
    const cursor = !note && to.cursor && to.cursor.tick >= startTick && to.cursor.tick < Math.min(endTick, until)
      ? to.cursor : null
    if (cursor?.string && !playable(instrumentFor(draft.sheet ?? emptySheet, lane), cursor.string, cursor.pitch))
      return message('이동할 줄의 튜닝이 달라졌습니다. 복사한 내용은 그대로입니다.')
    const at = note?.tick ?? cursor?.tick ?? startTick
    places.remember(copyPlace())
    const changed = selectedTrack !== to.track
    if (changed) selectTrack(to.track, at)
    else if (!beyond && view === 'score') notation.show(at)
    picked = [...to.ids]
    entry = cursor
    markRange(to.track, to.reversed ? endTick - 1 : startTick, to.reversed ? startTick : endTick - 1)
    if (view === 'roll') show(at, note?.pitch ?? cursor?.pitch ?? high)
    if (!beyond && mode === 'idle') {
      pausedTick = null
      updateTime(at)
    }
    if (changed) {
      render()
      if (view === 'score' && mode !== 'idle') notation.show(at)
      panel.followChoice()
    } else drawRoll()
    focusEditor()
  }
  function copyNotes() {
    const notes = pickedNotes()
    if (busy || !notes.length) return
    clipboard = { kind: 'notes', phrase: clip(notes) }
    places.copy(copyPlace())
    drawRoll()
  }
  const barsOf = ({ firstBar, lastBar }) => firstBar === lastBar ? firstBar : firstBar + '–' + lastBar
  const everyTrackChosen = () => !ui.copyTracks.hidden && ui.copyTracks.value === 'every'
  // The notes that are picked, or else the bars.
  function copySelection() {
    if (picked.length) return copyNotes()
    if (busy || !range || !track()) return
    const everyTrack = everyTrackChosen()
    // Every track goes back to its own, so only those that take notes are copied.
    const tracks = everyTrack ? all().filter(t => writableTrack(t)) : [track()]
    if (!tracks.length) return sourceOnly()
    clipboard = { kind: 'bars', every: everyTrack, ...barClip(song.ppq, range, tracks, t => stringsFor(draft.sheet, t), t => joinsFor(draft.sheet, t)) }
    places.copy(copyPlace(true))
    message(notices(barsOf(range) + '마디를 복사했습니다. 붙이면 고른 마디부터 덮어씁니다.'))
    drawRoll()
  }
  function cutSelection() {
    if (busy || !track()) return
    if (picked.length) {
      copyNotes()
      places.clear()
      removeNotes()
      // Cutting once more must not take the rest of the bar along.
      if (!picked.length) clearSelection()
      return
    }
    if (!range || sourceOnly()) return
    const bars = range, tracks = everyTrackChosen() ? all().filter(t => writableTrack(t)) : [track()]
    const next = inPlace(bars, tracks.map(t => ({ t, notes: [] })))
    copySelection()
    replaceBars(next, bars)
    message(notices(barsOf(bars) + '마디를 잘라냈습니다. 마디는 쉼표로 남습니다.'))
  }
  function duplicateSelection() {
    if (picked.length) return editFromRoll(repeatNotes)
    if (range && !busy) editFromRoll(() => editWholeBars({ kind: 'duplicate' }))
  }
  const comparedNoMore = '마디가 바뀌어 비교를 끝냈습니다. 지금 들리는 모습이 곡에 남았습니다.'
  function editWholeBars(edit, toEnd = false) {
    if (busy || !range) return
    const bars = toEnd ? { ...range, endTick: Math.max(range.endTick, writtenEnd(timing, draft)) } : range
    const next = editBars(timing, draft, bars, edit), compared = takes?.size() > 1
    checkedDraft(song, next.draft)
    stop(false)
    notePlayer.stop()
    // Another tempo leaves the bars where they are.
    if (edit.kind === 'tempo') {
      commit(next.draft)
      message(notices())
      return
    }
    resetLoop()
    picked = []
    entry = null
    tick = Math.min(next.start, Math.max(0, next.draft.sheet.endTick - 1))
    rangeAnchor = tick
    rangeFocus = Math.max(tick, next.end - 1)
    show(tick, high - 12)
    commit(next.draft, { movesBars: true })
    if (edit.kind === 'delete' && next.start >= maxTick) seek(range.startTick)
    message(notices(compared && comparedNoMore))
    if (edit.kind === 'insert' || edit.kind === 'duplicate') lesson.did('insert')
  }
  // An edit wholly outside the comparison belongs to the song as a whole.
  // Do not let a longer clip silently change the next bar of every version.
  function checkTakeBounds(start, end) {
    if (!takes) return
    const { startTick, endTick } = takes.range
    if (start >= endTick || end <= startTick || start >= startTick && end <= endTick) return
    throw new Error('비교 구간의 경계를 넘습니다. 구간 안에 맞추거나 비교를 끝내고 다시 시도하세요.')
  }
  // Notes for some tracks in the place of what sounds there between two ticks.
  // What a note held past them has left keeps its string.
  function inPlace({ startTick, endTick }, lanes, within = draft) {
    if (within === draft) checkTakeBounds(startTick, endTick)
    const edits = new Map(), positions = new Map(), cutShort = [], fragments = []
    for (const { t, notes, fingers = [] } of lanes) {
      const strings = stringsFor(within.sheet, t), joins = joinsFor(within.sheet, t), held = []
      const cleared = clearing(t, startTick, endTick).map(([before, after, source]) => {
        if (!source) {
          if (after) fragments.push([t.id, before.id])
          return [before, after]
        }
        const note = newNote(t, after, within)
        fragments.push([t.id, note.id])
        // What is left of the note before these bars no longer leads to the next one.
        if (joins.has(source.id)) cutShort.push([t.id, source.id])
        if (strings.has(source.id)) held.push({ id: note.id, string: strings.get(source.id), join: joins.get(source.id) })
        return [undefined, note]
      })
      edits.set(t, [...cleared, ...notes.map(note => [undefined, note])])
      if (fingers.length + held.length) positions.set(t.id, [...fingers, ...held])
    }
    let next = keptNotation(rewritten(within, edits))
    const trackOf = id => [...next.tracks, ...next.parts].find(t => t.id === id)
    for (const [id, fingers] of positions) next = fingering(next, trackOf(id), fingers)
    for (const [id, note] of cutShort) next = withJoins(next, trackOf(id), [[note, undefined]])
    return { draft: next, fragments }
  }
  // One step that changes whole bars, which stay selected.
  function replaceBars({ draft: changed, fragments }, { startTick, endTick }, cursor = null, edit) {
    // Bars without a note after them, or without any, are still part of the song.
    const sheet = changed.sheet ?? emptySheet, isShort = writtenEnd(scoreSong(song, changed), changed) < endTick
    const next = keptNotation(isShort && !song.id.startsWith('native-') ? { ...changed, sheet: { ...sheet, endTick } } : changed)
    if (song.midi) checkedDraft(song, next)
    if (fragments && takes && startTick >= takes.range.startTick && endTick <= takes.range.endTick)
      takes.include(fragments)
    notePlayer.stop()
    picked = []
    entry = cursor
    rangeAnchor = startTick
    rangeFocus = endTick - 1
    commit(next, edit)
  }
  // Bars of one track go to the track that is chosen now, and bars of every track to their own.
  function pasteBars(insert = false) {
    if (busy || clipboard?.kind !== 'bars' || !track() || sourceOnly()) return
    const at = range ?? selectionBar(timing, tick, horizon())
    if (!at) return
    const { startTick } = at, length = clipLength(clipboard, song.ppq), endTick = startTick + length
    let within = draft
    if (insert) {
      const first = selectionBar(timing, startTick, horizon()), bar = first.endTick - first.startTick
      within = editBars(timing, draft, first, { kind: 'insert', count: Math.ceil(length / bar), after: false }).draft
    }
    const tracks = [...within.tracks, ...within.parts], targets = landing(clipboard, tracks, tracks.find(isCurrent))
    const missing = targets.filter(({ t }) => !t || !writableTrack(t, within)).map(({ lane }) => lane.name)
    if (missing.length) throw new Error('복사한 트랙 가운데 ' + missing.join(', ') + '에는 붙일 수 없어 아무것도 바꾸지 않았습니다. 트랙 하나만 복사해서 붙여 넣으세요.')
    const lanes = targets.map(({ lane, t }) => {
      const instrument = instrumentFor(within.sheet, t), fingers = [], keepStrings = keepsStrings(within.sheet, t, instrument)
      const added = laneNotes(clipboard, lane, startTick, song.ppq).map(({ string, join, release, ...fields }) => {
        const note = newNote(t, fields, within)
        if (release && within.tracks.includes(t)) note.release = release
        if (keepStrings && playable(instrument, string, note.pitch)) fingers.push({ id: note.id, string, join })
        return note
      })
      return { t, notes: added, fingers }
    })
    const next = inPlace({ startTick, endTick }, lanes, within), compared = insert && takes?.size() > 1
    if (insert) {
      stop(false)
      resetLoop()
    }
    message(notices(compared && comparedNoMore))
    // Pasting on the way to the next TAB measure leaves the player on
    // the same string. A structural insert still resets its coordinates.
    const cursor = !insert && entry?.bar && entry.tick === startTick && entry.string ? entry : null
    replaceBars(next, { startTick, endTick }, cursor, { movesBars: insert })
    if (!insert) places.remember(copyPlace(true))
    if (lanes.some(({ notes }) => notes.length)) lesson.did('paste')
  }
  const keepsStrings = (sheet, t, instrument) => !song.id.startsWith('native-') && t.channel !== 9 &&
    (staffFor(sheet, t) || ['treble8', 'bass8'].includes(instrument.clef))
  function putPhrase(copied, at) {
    if (sourceOnly()) return
    const t = track(), positions = [], instrument = instrumentFor(draft.sheet, t)
    const keepStrings = keepsStrings(draft.sheet, t, instrument)
    const added = placed(copied, at, song.ppq).map(({ string, join, release, ...fields }) => {
      const note = newNote(t, fields)
      if (release && draft.tracks.includes(t)) note.release = release
      if (keepStrings && playable(instrument, string, note.pitch)) positions.push({ id: note.id, string, join })
      return note
    })
    if (takes && added.length) {
      const start = added.reduce((min, note) => Math.min(min, note.tick), Infinity)
      const end = added.reduce((max, note) => Math.max(max, note.tick + note.duration), 0)
      checkTakeBounds(start, end)
    }
    if (editOverlaps(draft, t, added.map((n) => [undefined, n]))) {
      message('붙일 자리에 같은 높이의 음이 이미 있습니다. 그 음을 지우거나 다른 자리를 고르세요.')
      return
    }
    message(notices())
    const before = { picked, entry }
    picked = added.map((n) => n.id)
    entry = null
    try { setNotes([...t.notes, ...added], { positions }) }
    catch (error) { picked = before.picked; entry = before.entry; throw error }
    show(added[0].tick, added[0].pitch)
    drawRoll()
    return true
  }
  function pasteNotes() {
    if (busy || !clipboard) return
    if (clipboard.kind === 'bars') return pasteBars()
    if (!track()) return message('붙여 넣을 파트가 없습니다. 파트를 먼저 추가하세요.')
    const { start, ticks } = beatAt(timing, tick)
    if (putPhrase(clipboard.phrase, entry?.tick ?? (tick - start < ticks / 2 ? start : start + ticks))) {
      places.remember(copyPlace())
      lesson.did('paste')
    }
  }
  function repeatNotes() {
    const notes = pickedNotes()
    if (busy || !notes.length) return
    const copied = clip(notes)
    putPhrase(copied, copied.start + copied.length)
  }
  const noteClock = noteTime(ui, { get ppq() { return song.ppq }, meter: at => meterAt(timing, at) })
  function values() {
    const n = {
      pitch: ui.pitch.valueAsNumber,
      velocity: ui.velocity.valueAsNumber,
      tick: noteClock.read(ui.tick),
      duration: noteClock.read(ui.duration),
    }
    if (noteClock.unit() === 'tick' && (!Number.isSafeInteger(n.tick) || n.tick < 0 ||
        (ui.duration.value && !Number.isSafeInteger(n.duration))))
      throw new Error('시작과 길이는 정수 틱으로 입력하세요. 곡 처음은 0틱입니다.')
    for (const field of mixed) if (ui[field].value === '' && !ui[field].validity.badInput &&
        propertyInput?.changes[field] !== null) n[field] = lead()[field]
    if (
      !fields.every((k) => Number.isSafeInteger(n[k])) ||
      n.pitch < 0 ||
      n.pitch > 127 ||
      n.velocity < 1 ||
      n.velocity > 127 ||
      n.tick < 0 ||
      n.duration < 1
    ) {
      throw new Error('음높이 0–127, 세기 1–127, 양수 길이를 입력하세요.')
    }
    return n
  }
  // Unapplied numbers belong to the exact selection, including its lead.
  // A redraw (playback, a mixer change, another editor's save) can replace
  // the other fields without moving this input to a different note.
  let propertyInput, drawnValues
  function pendingValues() {
    return !!propertyInput && propertyInput.track === selectedTrack && propertyInput.ids.length === picked.length &&
      propertyInput.ids.every((id, i) => id === picked[i]) && !!lead() && writable()
  }
  function readProperties(changed) {
    if (!drawnValues || !lead() || !writable()) return
    const changes = {}
    for (const field of fields) {
      const box = ui[field]
      // A browser reports an incomplete number as an empty string. It must
      // not become a deliberately blank mixed value on restoration.
      if (box.validity.badInput || (changed !== box && propertyInput?.changes[field] === null && !box.value))
        changes[field] = null
      else if (box.value !== drawnValues[field]) changes[field] = box.value
    }
    propertyInput = Object.keys(changes).length ? { track: selectedTrack, ids: picked, changes } : undefined
  }
  function showSaveState(pending = false) {
    updateControl(ui.save, { disabled: !song || inspecting || busy || !(dirty() || pending) })
    updateControl(ui.cancelProperties, { disabled: busy || !pending && !inspectingNote })
    writeLabel(ui.saved, pending ? '속성 입력 중' : dirty() ? '편집 중' : '저장됨')
  }
  function inputProperties(changed) {
    // A rejection describes the previous input. Do not erase notices
    // that arrived since, or claim the new values have been applied.
    clearPropertyError()
    readProperties(changed)
    noteClock.describe(!!propertyInput)
    showSaveState(pendingValues())
    updateProposalPanel()
  }
  ui.properties.oninput = event => {
    if (event.target !== ui.timeUnit) inputProperties(event.target)
  }
  // Setting scrollLeft, even to its current value, can force layout of
  // the entire score. Only reset a row the musician actually scrolled.
  let propertiesScrolled = false
  ui.properties.onscroll = () => { propertiesScrolled = ui.properties.scrollLeft !== 0 }
  ui.timeUnit.onchange = () => {
    if (!drawnValues || !noteClock.switchUnit(drawnValues, mixed)) {
      ui.timeUnit.value = noteClock.unit()
      propertyError = notices('단위를 바꾸려면 시작과 길이를 먼저 확인하세요.')
      return message(propertyError)
    }
    inputProperties()
  }
  function drawRoll() {
    if (!song || !track()) return
    const t = track(),
      n = lead(),
      editable = writable()
    roll.draw({
      ppq: song.ppq,
      trackIndex: all().indexOf(t),
      beats: span(),
      first,
      high,
      octaves,
      loop, maxTick,
      notes: t.notes,
      drum: t.channel === 9,
      picked: new Set(picked),
      lead: n,
      writable: editable,
      entry: n ? null : entry,
      step: step(),
      meter: (v) => meterAt(timing, v),
    })
    drawInspector(t, n, editable)
  }
  function drawInspector(t, n, editable) {
    const at = n ?? insertionPoint(), chosen = pickedNotes()
    // Where the picked notes differ, a field is empty until a value is typed for all.
    mixed = ['duration', 'velocity'].filter((field) => chosen.some((note) => note[field] !== n[field]))
    for (const field of ['duration', 'velocity']) {
      const placeholder = mixed.includes(field) ? '여러 값' : ''
      if (ui[field].placeholder !== placeholder) ui[field].placeholder = placeholder
    }
    if (!pendingValues()) {
      clearPropertyError()
      propertyInput = undefined
    }
    drawnValues = {
      pitch: String(at.pitch), tick: noteClock.format(at.tick),
      velocity: mixed.includes('velocity') ? '' : String(at.velocity),
      duration: mixed.includes('duration') ? '' : noteClock.format(n?.duration ?? step()),
    }
    const readOnly = !editable
    for (const field of fields) {
      const box = ui[field], typed = propertyInput?.changes[field]
      const value = typed === undefined ? drawnValues[field] : typed ?? ''
      if (box.value !== value || (typed !== null && box.validity.badInput)) box.value = value
      if (box.readOnly !== readOnly) box.readOnly = readOnly
    }
    const showDetails = view === 'score' && !!n && editable
    noteClock.describe(!!propertyInput, showDetails ? { tick: n.tick, count: chosen.length } : null)
    const locked = busy || !editable
    const disabled = locked || !n
    for (const button of [ui.apply, ui.quantize]) updateControl(button, { disabled })
    updateControl(ui.setLength, { disabled: disabled || chosen.every((note) => note.duration === step()) })
    updateControl(ui.insert, { disabled: locked })
    updateControl(ui.rest, { disabled: locked })
    showSaveState(!!propertyInput)
    drawNotation()
    labelEntry(n, at, showDetails)
  }
  // The place that the next key works on, in the words of the instrument. The string of a
  // note is known only once the score is drawn.
  function labelEntry(n, at, showDetails) {
    const frets = view === 'score' && track().channel !== 9 && ['score-tab', 'tab'].includes(ui.profile.value)
    const instrument = frets && instrumentFor(draft.sheet, track())
    const string = frets && (n ? notation.stringOf(n.id) : entry?.string)
    const fret = string ? fretAt(instrument, string, at.pitch) : null
    const whole = view === 'score' && !n && range && (!entry || entry.bar)
    writeLabel(ui.noteName, picked.length > 1 ? picked.length + '개 음'
      : whole ? barsOf(range) + '마디' + (string ? ' · ' + string + '번 줄' : '')
        : !n && !entry ? '고른 음 없음'
          : (fret === null ? '' : string + '번 줄 ' + fret + '프렛 · ') + pitchName(at.pitch))
    // The score label opens the fields even with the toolbar button put away.
    const details = ui.noteDetails
    if (showDetails && ui.noteName.parentNode !== details) {
      details.prepend(ui.noteName)
      if (propertiesScrolled) ui.properties.scrollLeft = 0
    } else if (!showDetails && ui.noteName.parentNode === details) details.before(ui.noteName)
    updateControl(details, { hidden: !showDetails, disabled: busy })
    const canJump = whole && places.next(selectedTrack, range, picked)
    const ask = arrangements?.question && bridge.keeperAccess?.list && range?.endTick <= songEnd ? ' · K 질문' : ''
    writeLabel(ui.entryHint, view !== 'score' || n || !writable() ? ''
      : ui.profile.value === 'numbered' ? '1~7로 음을 고르고 Enter나 화살표로 넣으세요.'
        : !frets ? '넣을 자리를 누르고 Enter를 누르세요.'
          : entry && !entry.bar ? '프렛 번호 → · Shift+←→ 음 선택 · M 마디 선택'
            : takes ? barsOf(takes.range) + '마디 ' + takes.active() + '안 · A/B/C 전환' + ask + (canJump ? ' · J 오가기' : '')
              : canJump ? 'J 복사한 곳과 오가기 · ←→ 마디 이동' + ask
                : range && range.endTick <= songEnd ? '←→ 마디 이동 · Shift+←→ 선택 · B 사본 만들기'
                  : '숫자로 프렛 입력 · ←→ 마디 이동 · Shift+←→ 마디 선택')
  }
  function drawScore(updateCursor = true) {
    if (inspecting || view !== 'source' || !score || !song) return
    const i = song.tracks.findIndex((t) => t.id === selectedTrack)
    const index = song.tracks[i]?.index
    // Showing a hidden original invalidates layout. Let the width observer
    // decide whether it needs new line breaks after the controls settle.
    if (written?.score === score && written.index === index && written.profile === ui.profile.value &&
        written.colors === colors && scoreCursor?.parentNode === ui.score) return
    if (score.tracks[index]) {
      const width = ui.score.clientWidth
      barBoxes = drawOriginalPart(ui.score, bridge, score, index, ui.profile.value)
      sourceViewport.clear()
      scoreCursor = document.createElement('span')
      scoreCursor.className = 'ms-bar-highlight'
      ui.score.append(scoreCursor)
      written = { score, index, profile: ui.profile.value, colors, width }
      lastBar = null
      if (updateCursor) updateTime(tick)
    }
  }
  function updateProposalPanel() {
    proposals?.update(song && !inspecting && song.kind !== 'audio' ? song : undefined,
      song && !inspecting && song.kind !== 'audio' ? track() : undefined, range, song && (dirty() || pendingValues()), busy)
  }
  // A step that leaves the last written bar can stand on the blank bar
  // beyond it. Merely placing the cursor there does not lengthen the song.
  const horizon = () => Math.max(maxTick, entry ? entry.tick + 1 : 0)
  function pickedSpan() {
    let start = Infinity, last = 0
    for (const note of pickedNotes()) {
      start = Math.min(start, note.tick)
      last = Math.max(last, note.tick + Math.max(1, note.duration) - 1)
    }
    return start === Infinity ? null : { start, last }
  }
  function markPickedBars() {
    const extent = pickedSpan()
    if (extent) return markRange(selectedTrack, extent.start, extent.last)
  }
  function clearSelection() {
    if (busy || !song || inspecting || song.kind === 'audio' || !track()) return
    if (!range && !picked.length && !entry && !anchor) return
    picked = []
    entry = anchor = null
    range = rangeAnchor = rangeFocus = undefined
    if (mode !== 'playing' && scoreCursor) {
      lastBar = null
      scoreCursor.hidden = true
    }
    arrangement.selectRange(range)
    updateProposalPanel()
    drawRoll()
  }
  // Move the selection independently of the playhead and the loop. An action
  // that also picks notes or seeks can now update the editor once at the end.
  function markRange(id, start, end) {
    if (!song || !track() || selectedTrack !== id) return
    const next = selectionSpan(timing, start, end, horizon())
    rangeAnchor = next ? start : undefined
    rangeFocus = next ? end : undefined
    if (next && !loop) writeBounds(next)
    if (range?.startTick === next?.startTick && range?.endTick === next?.endTick) return
    range = next
    updateProposalPanel()
    arrangement.selectRange(range)
    return true
  }
  function selectRange(id, start, end) {
    if (!markRange(id, start, end)) return
    drawNotation()
    // A lane drag changes the span without moving the playhead or
    // redrawing the note fields. Keep the label under the score in step.
    if (view === 'score' && !picked.length) labelEntry(null, insertionPoint(), false)
  }
  // What is under the pointer is picked as by a click, unless it is picked already.
  // The song goes on where it is, and nothing is heard.
  function pickUnder({ ids, tick: at, pitch, string }) {
    if (ids) {
      if (ids.every(id => picked.includes(id))) return
      picked = ids
      entry = null
      markPickedBars()
    } else {
      if (pitch !== undefined) return placeEntry(at, pitch, insertionPoint().velocity, string)
      picked = []
      entry = null
      if (!range || at < range.startTick || at >= range.endTick) markRange(selectedTrack, at, at)
    }
    drawRoll()
  }
  function openMenu(event, under) {
    if (busy || inspecting || !song || song.kind === 'audio' || !track()) return
    if (under) pickUnder(under)
    if (!picked.length && !range) return
    pointed.open(event, picked.length ? 'notes' : entry && !entry.bar ? 'place' : 'bars', { hears: view === 'score' })
  }
  function openRangeMenu(id) {
    if (busy || !song || !proposals) return false
    if (selectedTrack !== id) chooseTrack(id)
    if (!range) selectRange(id, tick, tick)
    if (!range) return false
    proposals.open()
    diagnostic('context_menu', 'ok', 'arrangement_selection')
    return true
  }
  function selectTrack(id, at) {
    if (selectedTrack !== id) {
      anchor = null
      rangeAnchor = rangeFocus = at ?? tick
      ui.score.scrollTop = ui.score.scrollLeft = 0
      stopTake()
    }
    selectedTrack = id
    picked = []
    entry = null
    if (view === 'source' && (draft.parts.includes(track()) || !score)) view = 'score'
    const current = track()
    const page = song.ppq * span()
    // A lane click will move the playhead. The toolbar and track names
    // instead keep the page the musician was editing, even if scrolled.
    const from = at != null && (at < first || at >= first + page) ? Math.floor(at / page) * page : first
    showNotes(current, from, at ?? tick)
  }
  // Turns the keys to the note that sounds nearest to a place on the page.
  function showNotes(current, from, at) {
    const n = current && noteInView(current.notes, from, from + song.ppq * span(), at)
    if (current?.channel === 9 && octaves === 2 && (!n || (n.pitch >= 31 && n.pitch <= 55))) high = 55
    else if (n) high = centered(n.pitch)
  }
  function chooseTrack(id, at) {
    selectTrack(id, at)
    // Read the source width before changing the toolbar and track list.
    // The width observer handles a different final size after layout.
    try { drawScore(false) } finally { render() }
  }
  function updateArrangement() {
    if (!song) return
    const length = Math.max(song.ppq * 16, maxTick)
    function marks(width) {
      if (song.bars?.length) {
        const labels = []
        let lastX = -Infinity
        for (const bar of song.bars) {
          const x = (bar.tick / length) * width
          if (x - lastX >= 52) {
            labels.push({ tick: bar.tick, bar: bar.index + 1 })
            lastX = x
          }
        }
        return labels
      }
      const items = [],
        minTicks = (length * 60) / Math.max(1, width)
      for (let i = 0; i < timing.meters.length; i++) {
        const meter = timing.meters[i],
          end = Math.min(length, timing.meters[i + 1]?.tick ?? length)
        const start = meterAt(timing, meter.tick)
        const stride = 2 ** Math.max(0, Math.ceil(Math.log2(minTicks / start.barTicks)))
        for (let j = 0; meter.tick + j * start.barTicks < end; j += stride)
          items.push({ tick: meter.tick + j * start.barTicks, bar: start.bar + j })
      }
      return items
    }
    const tracks = all()
    panel.setTrackCount(tracks.length)
    arrangement.draw({
      range,
      bars: song.bars,
      meters: timing.meters,
      ppq: song.ppq,
      tracks,
      selected: selectedTrack,
      solo: soloed(),
      mute,
      length,
      marks,
      loop,
    })
  }
  // An edit, an undo or a save can take picked notes away.
  function keepPicked() {
    if (!picked.length) return
    const notes = track()?.notes
    picked = notes ? picked.filter(id => noteById(notes, id)) : []
  }
  function showView() {
    const source = view === 'source', staff = view === 'score', piano = view === 'roll'
    // The rhythm stands with the note values, which each view has in another row.
    if (piano !== ui.rollTools.contains(ui.feelLabel)) {
      if (piano) ui.setLength.before(ui.feelLabel)
      else ui.scoreTools.querySelector('[data-tool=palette]').append(ui.feelLabel)
    }
    // The roll's sticky position starts at the left of the whole row,
    // even before scrolling past the entry controls to reach the numbers.
    const positionRow = piano ? ui.properties : ui.noteValues
    if (ui.notePosition.parentNode !== positionRow) positionRow.prepend(ui.notePosition)
    updateControl(ui.noteValues, { hidden: !piano && !inspectingNote && !pendingValues() })
    for (const control of [ui.rollTools, ui.roll]) updateControl(control, { hidden: !piano })
    for (const option of ui.profile.options) {
      if (option.value !== 'slash' && option.value !== 'numbered') continue
      if (source && option.selected) ui.profile.value = 'score-tab'
      updateControl(option, { disabled: source })
    }
    updateControl(ui.score, { hidden: !source })
    updateControl(ui.profile, { hidden: piano || staff && track()?.channel === 9 })
    updateControl(ui.paperZoom, { hidden: !staff })
    updateControl(ui.editor, { hidden: source || !track() })
    ui.document.classList.toggle('is-scoring', !piano)
    updateControl(ui.sourceView, { pressed: source })
    updateControl(ui.scoreView, { pressed: staff })
    updateControl(ui.rollView, { pressed: piano })
  }
  function render() {
    const audio = song?.kind === 'audio'
    if (inspecting || !song || audio) preparePositions()
    updateControl(ui.document, { hidden: !song || inspecting || audio })
    updateControl(ui.audio, { hidden: !audio || inspecting })
    updateControl(ui.start, { hidden: !!song || inspecting })
    updateControl(ui.inspect, { hidden: !inspecting })
    showSaveState()
    updateControl(ui.fileMenu, { hidden: !song || inspecting })
    accessPanel?.select(inspecting || busy ? undefined : song)
    updateControl(ui.warnings, { hidden: inspecting || !song?.warnings?.length })
    // Inspecting a CPR temporarily covers the editor. Stop polling for
    // proposals without switching the editor to a different project.
    if (inspecting) {
      ui.arrangePanel.open = false
      inputs.update(null)
      return
    }
    if (!song || audio) {
      updateProposalPanel()
      notation.draw(null)
      inputs.update(null)
    }
    if (!song) return
    writeLabel(ui.name, song.title)
    updateControl(ui.original, { hidden: !audio && !song.source })
    updateControl(ui.gpTextCopy, { hidden: !bridge.notationEngine || song.kind !== 'gp' || !song.source || !gpBinaryFile(song.source.name) })
    updateControl(ui.exportGp, { hidden: song.id.startsWith('native-') || (!song.gpSource && !['phrase', 'midi', 'dawproject'].includes(song.kind)) })
    updateControl(ui.gpEditor, { hidden: !bridge.notationEngine || (song.kind === 'gp' ? !score : ui.exportGp.hidden) })
    updateControl(ui.scoreFromProject, { hidden: !canTranscribe || song.kind === 'gp' || ui.exportGp.hidden })
    updateControl(ui.exportWave, { hidden: audio || !bridge.renderWave })
    updateControl(ui.cprShow, { hidden: song.kind !== 'cubase' || !song.source })
    writeLabel(ui.export, audio ? 'WAV 내보내기' : 'MIDI 내보내기')
    if (audio) {
      waveEditor.render(draft.audioEdit, busy, past.length > 0, future.length > 0)
      return
    }
    if (!track()) {
      selectedTrack = all()[0]?.id
      entry = null
    }
    timing = scoreSong(song, draft)
    keepPicked()
    const tracks = all(), selected = track()
    preparePositions(selected?.notes)
    showTrack(tracks, selected, busy)
    ui.trackHeading.style.setProperty('--track', trackColor(Math.max(0, tracks.indexOf(selected))))
    drawSound()
    writeLabel(ui.count, String(all().length))
    updateControl(ui.undo, { disabled: busy || !past.length })
    updateControl(ui.redo, { disabled: busy || !future.length })
    updateControl(ui.scoreView, { disabled: !track() })
    updateControl(ui.sourceView, { hidden: !score || !song.tracks.some((t) => t.id === selectedTrack) })
    updateControl(ui.printHost, { hidden: !track() })
    if (ui.printHost.inert !== busy) ui.printHost.inert = busy
    showView()
    // A range goes on repeating when the last note in it is taken away.
    songEnd = writtenEnd(timing, draft)
    maxTick = Math.max(songEnd, loop?.endTick ?? 0)
    if (track()) {
      range = rangeAnchor === undefined ? undefined : selectionSpan(timing, rangeAnchor, rangeFocus, horizon())
    } else {
      range = rangeAnchor = rangeFocus = undefined
      notation.draw(null)
      inputs.update(null)
    }
    updateProposalPanel()
    if (ui.seek.max !== String(maxTick)) ui.seek.max = String(maxTick)
    if (ui.seek.step !== '1') ui.seek.step = '1'
    updateArrangement()
    drawRoll()
    updateTime(tick)
  }
  function initialDraft(s) {
    return s.kind === 'audio' ? { audioEdit: s.audio.edit } : { tracks: s.tracks, parts: identified(s.parts), ...(s.sheet && { sheet: s.sheet }) }
  }
  // Notes are picked by ID, and a part can be stored without them. A note without
  // one is named by its place, so it has the same name whenever the song is read.
  const identified = (parts) => parts.map((part) => {
    if (part.notes.every((n) => n.id != null)) return part
    const taken = new Set(part.notes.map((n) => n.id))
    const named = ({ tick, pitch }) => {
      let turn = 0, id
      do id = ['at', tick, pitch, turn++].join(':')
      while (taken.has(id))
      taken.add(id)
      return id
    }
    return { ...part, notes: part.notes.map((n) => (n.id != null ? n : { ...n, id: named(n) })) }
  })
  let scoreArchive
  function readOriginal(file, archive) {
    const input = scoreSource(file.name, decode(file.data), { gpEncoding: file.gpEncoding })
    if (input instanceof GpBinarySource) return input.read(bridge.notationEngine).score
    if (typeof input === 'string') return parseAlphaTex(bridge.notationEngine, input)
    return archive
      ? readStudioScore(bridge.notationEngine, archive, input, new bridge.notationEngine.Settings())
      : bridge.score(input)
  }
  // Keep one previous original while switching between GP scores. A save
  // can replace song without replacing the original, so capture the source
  // and revision at read time. Never keep a layout, draft or backing here.
  let currentGp, previousGp
  function openGp(project, file) {
    const { id, revision } = project, { name, data } = file
    const saved = previousGp
    previousGp = currentGp?.id === id ? undefined : currentGp
    currentGp = undefined
    if (saved && saved.id === id && saved.revision === revision && saved.name === name && saved.data === data) {
      currentGp = saved
      return saved.score
    }
    const original = readOriginal(file, scoreArchive)
    if (!original.backingTrack) currentGp = { id, revision, name, data, score: original }
    return original
  }
  function install(s) {
    // A stem export requests each track separately. End it before the
    // next track could be read from another project or revision.
    waveExport?.destroy()
    notePlayer.stop()
    stop(false)
    playback.reset()
    backing.project(s.id, s.source?.data)
    waveEditor?.deactivate()
    if (song?.id !== s.id || song.revision !== s.revision || song.source?.data !== s.source?.data) {
      rangeAnchor = rangeFocus = 0
      panel.reset()
      for (const pane of [ui.document, ui.score, ui.paper]) pane.scrollTop = pane.scrollLeft = 0
    }
    song = s
    propertyInput = propertyError = drawnValues = undefined
    noteClock.set('beat')
    inspectingNote = false
    inspecting = false
    baseline = initialDraft(s)
    draft = baseline
    past = []
    future = []
    refused = undefined
    picked = []
    first = 0
    high = 78
    octaves = 2
    tick = openedAt = headThen = 0
    ui.library.value = s.id
    ui.warnings.open = false
    score = null
    if (!gpArchive(s)) currentGp = previousGp = undefined
    written = undefined
    // Clearing the original also releases its suspended track. An audio
    // project won't replace that layout with another score.
    scoreCursor = null
    barBoxes.clear()
    ui.score.replaceChildren()
    sourceViewport.clear()
    takes = switched = null
    if (s.kind === 'audio') {
      places.clear()
      waveEditor.open(s.audio)
      return
    }
    notePlayer.prepare?.()
    configureRhythm()
    mute = new Set(
      all()
        .filter((t) => t.muted)
        .map((t) => t.id),
    )
    solo = new Set(
      all()
        .filter((t) => t.solo)
        .map((t) => t.id),
    )
    resetLoop()
    anchor = null
    const file = notationFile(song)
    if (song.kind === 'gp' && file) {
      try {
        if (gpArchive(song)) {
          score = openGp(song, file)
          if (bridge.loadScoreArchive) backing.source(score)
        } else score = readOriginal(file)
        for (const part of draft.tracks) {
          const mix = score.tracks[part.index]?.playbackInfo
          if (mix?.isMute) mute.add(part.id)
          if (mix?.isSolo) solo.add(part.id)
        }
      } catch (e) {
        fail(e)
      }
    }
    ui.warningList.replaceChildren(
      ...(s.warnings ?? []).map((warning) => {
        const item = document.createElement('li')
        item.textContent = warning
        return item
      }),
    )
    const staff = s.sheet?.staves[0]
    view = score ? 'source' : staff ? 'score' : 'roll'
    // Keep a valid fallback if the remembered track disappeared. Engrave
    // only after the draft, selected track, view and profile agree.
    selectTrack(view === 'score' ? staff.id : all()[0]?.id)
  }
  function viewport() {
    if (song.kind === 'audio') return waveEditor.viewport()
    return {
      selectedTrack,
      rangeAnchor, rangeFocus,
      picked,
      zoom: ui.zoom.value,
      noteUnit: noteClock.unit(),
      snap: ui.snap.value, feel: ui.feel.value, entry,
      first,
      high,
      octaves,
      view, profile: ui.profile.value, paperZoom: ui.paperZoom.value,
      tick,
      loop,
      a: ui.loopA.value,
      b: ui.loopB.value,
      mute: [...mute],
      solo: [...solo],
    }
  }
  function restoreView(state) {
    if (song.kind === 'audio') {
      render()
      waveEditor.restore(state)
      return
    }
    if (all().some((t) => t.id === state.selectedTrack)) {
      selectTrack(state.selectedTrack)
      rangeAnchor = state.rangeAnchor
      rangeFocus = state.rangeFocus
    }
    picked = state.picked ?? []
    ui.zoom.value = state.zoom ?? '16'
    noteClock.set(state.noteUnit)
    if (state.snap) ui.snap.value = state.snap
    if (state.feel) ui.feel.value = state.feel
    configureRhythm()
    entry = state.entry ?? null
    first = state.first
    high = state.high
    octaves = state.octaves === 1 ? 1 : 2
    if (state.profile) ui.profile.value = state.profile
    if (state.paperZoom) ui.paperZoom.value = state.paperZoom
    view = state.view === 'score' ? 'score'
      : state.view === 'source' && score && song.tracks.some(t => t.id === selectedTrack) ? 'source' : 'roll'
    loop = state.loop
    ui.loopA.value = state.a
    ui.loopB.value = state.b
    mute = new Set(state.mute)
    solo = new Set(state.solo)
    render()
    drawScore()
    updateTime(Math.min(state.tick, maxTick))
    // The original score opens at its bar and does not turn the page of the roll.
    openedAt = view === 'source' ? range?.startTick ?? tick : first
    headThen = tick
    setLoop(loop)
  }
  function scoreBarAt(event) {
    if (!song || busy || view !== 'source') return
    const r = ui.score.getBoundingClientRect()
    const x = event.clientX - r.left + ui.score.scrollLeft,
      y = event.clientY - r.top + ui.score.scrollTop
    const cell = [...barBoxes].find(([, b]) => x >= b.x && x < b.x + b.w && y >= b.y && y < b.y + b.h)
    if (!cell) return
    const occurrences = song.bars.filter((b) => b.index === cell[0])
    return occurrences.find((b) => b.tick <= tick && tick < b.end) ??
      occurrences.find((b) => b.tick >= tick) ?? occurrences[0]
  }
  ui.score.oncontextmenu = event => {
    const bar = !isMenuKey(event) && scoreBarAt(event)
    if (bar) openMenu(event, { tick: bar.tick })
    else if (isMenuKey(event)) openMenu(event)
  }
  ui.score.onclick = event => {
    const bar = scoreBarAt(event)
    if (!bar) return clearSelection()
    picked = []
    markRange(selectedTrack, event.shiftKey && anchor ? anchor.tick : bar.tick, bar.tick)
    if (event.shiftKey && anchor) {
      ui.loopA.value = Math.min(anchor.tick, bar.tick) / song.ppq
      ui.loopB.value = Math.max(anchor.end, bar.end) / song.ppq
      setLoop(bounds())
      seek(Math.min(anchor.tick, bar.tick), false)
    } else {
      anchor = bar
      seek(bar.tick, false)
    }
    // The bar with the playhead can be chosen as well.
    openedAt = bar.tick
  }
  function discard() {
    return !song || !(dirty() || pendingValues()) || window.confirm('저장하지 않은 편집을 버리고 여시겠습니까?')
  }
  function libraryStatus(text, failed = false) {
    for (const el of [ui.libraryStatus, ui.recentStatus]) {
      el.textContent = text
      el.hidden = !text
    }
    ui.retryLibrary.hidden = !failed
  }
  async function library() {
    libraryRequest?.abort()
    const request = new AbortController()
    libraryRequest = request
    libraryStatus('프로젝트 목록을 읽는 중…')
    try {
      const { projects } = await bridge.command({ op: 'list' }, request.signal)
      if (!active() || request.signal.aborted) return
      ui.library.replaceChildren(
        new Option('프로젝트 선택', ''),
        ...projects.map((p) => new Option(p.title, p.id)),
      )
      ui.recent.replaceChildren(
        ...projects.map((p) => labelButton(p.title, () => operation(() => open({ op: 'open', id: p.id })))),
      )
      libraryStatus(projects.length ? '' : '저장한 프로젝트가 없습니다.')
      if (song) ui.library.value = song.id
    } catch (error) {
      if (active() && !request.signal.aborted) libraryStatus('프로젝트 목록을 읽지 못했습니다. ' + error.message, true)
    } finally {
      if (libraryRequest === request) libraryRequest = null
    }
  }
  function cancelInitialOpen() {
    initialOpen?.abort()
    initialOpen = null
  }
  async function operation(fn, propagate = false) {
    if (busy || !active()) return
    if (!commitPending()) {
      if (propagate) throw new Error(ui.message.textContent)
      return
    }
    cancelInitialOpen()
    busy = true
    ui.editor.inert = true
    ui.document.setAttribute('aria-busy', 'true')
    render()
    const id = ++owner
    const commands = [ui.create, ui.createGuitar, ui.startGuitar, ui.learn, ui.startLesson, ui.import, ui.startImport, ui.cprImport, ui.library,
      ui.reload, ui.export, ui.exportGp, ui.exportWave, ui.gpEditor, ui.addTrack,
      ui.midiScore, ui.startMidiScore, ui.scoreFromProject]
    for (const el of commands) el.disabled = true
    try {
      message('')
      told = false
      return await fn()
    } catch (e) {
      if (propagate) throw e
      if (active() && id === owner) {
        if (isConflict(e)) {
          told = missed = true
          // What was changed since can go together with the save that waits.
          refused &&= { draft: refused.draft }
          message('다른 곳에서 이 곡을 먼저 저장해서 하던 일을 마치지 못했습니다. 곡을 확인하고 다시 하세요.')
        } else fail(e)
      }
    } finally {
      if (active() && id === owner) {
        busy = false
        ui.editor.inert = false
        ui.document.removeAttribute('aria-busy')
        for (const el of commands) el.disabled = false
        render()
        if (missed) void catchUp()
      }
    }
  }
  // Shows what another editor saved, with the edits made here on top, and returns what
  // is new. From there, undo leads back through what this page has shown. Where the two
  // do not go together it says so and changes nothing.
  function takeIn(saved) {
    const audio = song.kind === 'audio', reimported = saved.source?.data !== song.source?.data
    const here = draft, before = baseline, theirs = initialDraft(saved)
    // What is undone on the way to a save that waits comes back with it. What was undone before that does not.
    const waited = refused?.draft
    const next = reimported ? !pendingValues() && isSameState(here, here.base ?? before) && theirs : takenIn(saved, before, here, theirs, waited)
    if (!next) {
      if (refused?.saved !== saved) refused = { saved, draft: waited ?? here }
      message(notices())
      return undefined
    }
    if (reimported) {
      const state = viewport()
      install(saved)
      restoreView(state)
      remember()
      return { reimported, changed: [] }
    }
    // The other versions do not have what somebody else has put in these bars, or have other bars there.
    const isApart = takes && !(sameScoreValue(timing.meters, scoreSong(saved, next).meters) && takes.same(here, next))
    const compared = isApart && takes.size() > 1
    if (isApart) takes = switched = null
    // A revision from outside this editor carries no insertion/deletion
    // history. Its bar numbers alone cannot prove the old addresses.
    places.clear()
    past.push(stepHere({ movesBars: !audio }))
    changeSteps(steps => stepsOnTop(steps, saved, before, theirs, takes?.renamed), next)
    if (!audio) readProperties()
    refused = undefined
    song = saved
    baseline = theirs
    draft = next
    render()
    if (!audio) refreshSound()
    remember()
    return { reimported, compared, changed: audio ? [] : changedTracks(here, next) }
  }
  const apartMessage = '다른 곳에서 이 곡을 저장했는데 여기서 고친 것과 합치지 못했습니다. 고친 것을 실행 취소하면 저장본을 불러옵니다. 남기려면 다른 이름으로 저장하세요.'
  const unreadMessage = '다른 곳에서 이 곡을 저장했는데 아직 불러오지 못했습니다.'
  const lackingMessage = '다시 실행한 편집과 합칠 수 없어, 다른 곳에서 저장한 변경을 뺐습니다. 실행 취소로 되돌릴 수 있습니다.'
  // One save can wait, or have come in, while this state leaves out another.
  const notices = (news) => [news, refused && (refused.saved ? apartMessage : unreadMessage), draft.lacking && lackingMessage].filter(Boolean).join(' ')
  function tellTaken({ reimported, compared, changed }) {
    const names = changed.slice(0, 3).map(({ name }) => name).join(', ') + (changed.length > 3 ? ' 외 ' + (changed.length - 3) + '개' : '')
    message(notices('다른 곳에서 저장한 변경을 불러왔습니다' + (names && ': ' + names) + '.'
      + (reimported ? ' 원본 파일이 바뀌어 실행 취소 기록은 지웠습니다.' : ' 실행 취소로 되돌릴 수 있습니다.')
      + (compared ? ' ' + comparedNoMore : '')))
  }
  // What comes in from elsewhere waits until no pointer is down, so that the
  // score does not change under a drag.
  const held = new Set()
  let handsOff
  const press = (e) => { if (e.button === 0) held.add(e.pointerId) }
  const release = (e) => {
    held.delete(e.pointerId)
    // The drag or click that ends here comes first.
    setTimeout(() => handsOff?.())
  }
  host.addEventListener('pointerdown', press, true)
  window.addEventListener('pointerup', release, true)
  window.addEventListener('pointercancel', release, true)
  // A menu of the system that opens under a press takes the release with it.
  const move = (e) => { if (!e.buttons && held.has(e.pointerId)) release(e) }
  window.addEventListener('pointermove', move, true)
  // Another editor, such as a Keeper, can save the song that is open here.
  // `told`: the page already says that the song was saved elsewhere, and what to do.
  // `refused`: the save that waits, read again when the page is opened again, and the state here when it began to.
  let looking = false, missed = false, told = false, refused, doubt
  async function catchUp() {
    missed = true
    if (looking) return
    looking = true
    while (missed && song && !busy && !inspecting && active()) {
      missed = false
      // What came while this one failed is asked all the same.
      await takeLatest().catch((e) => {
        if (!told) message(doubt = '다른 곳에서 저장한 것이 있는지 확인하지 못했습니다. ' + e.message)
      })
    }
    looking = told = false
  }
  async function takeLatest() {
    const { id, revision } = song
    let waits = refused
    // Another song, a save here or one that waits since then makes an answer old. An edit does not.
    const isOld = () => busy || inspecting || song.id !== id || song.revision !== revision || refused !== waits
    // The save that waited was taken back in the file.
    const isTakenBack = (answer) => {
      if (answer.revision !== revision) return false
      refused = undefined
      if ([apartMessage, unreadMessage].some((said) => ui.message.textContent.startsWith(said))) message(notices())
      return true
    }
    const latest = await bridge.command({ op: 'revision', id })
    if (!active()) return
    if (ui.message.textContent === doubt) message(notices())
    // The save that waits is not the last one any more, whether or not that can be read.
    if (waits && refused === waits && latest.revision !== waits.saved?.revision) refused = waits = { draft: waits.draft }
    if (isOld()) {
      missed = true
      return
    }
    if (isTakenBack(latest) || latest.revision === waits?.saved?.revision) return
    const saved = await bridge.command({ op: 'open', id })
    while (held.size) await new Promise((resolve) => { handsOff = resolve })
    if (!active()) return
    if (isOld()) {
      missed = true
      return
    }
    const taken = !isTakenBack(saved) && takeIn(saved)
    if (taken && !told) tellTaken(taken)
  }
  function remember() {
    if (!song) return
    const pending = pendingValues()
    const unsaved = dirty() || pending
    const state = { viewport: viewport() }
    if (pending) state.propertyInput = propertyInput
    if (unsaved || takes) Object.assign(state, { song, baseline, draft, past, future, takes, refused: refused && { draft: refused.draft } })
    bridge.remember(song.id, state, unsaved)
  }
  async function open(command, { reload = false, signal, restore } = {}) {
    // First, because the song to open can be the one that is open.
    remember()
    const prior = command.op === 'open' && !reload ? bridge.recall(command.id) : null
    const result = prior?.song ?? (command.op === 'save-as' ? await saveProject(command) : await bridge.command(command, signal))
    if (!active() || signal?.aborted) return
    if (gpArchive(result) && bridge.notationEngine && bridge.loadScoreArchive && !scoreArchive) {
      // Read Studio's keyboard staff table on the first display as well as
      // in the GP editor. MIDI and audio sessions do not need the ZIP reader.
      scoreArchive = await bridge.loadScoreArchive()
      if (!active() || signal?.aborted) return
    }
    if (result.kind === 'audio' && !waveEditor) {
      const { audioEditor } = await import('./audio-editor.mjs')
      if (!active() || signal?.aborted) return
      waveEditor = audioEditor(ui.audio, palette, {
        error: fail,
        change: audioEdit => { if (!busy) commit({ ...draft, audioEdit }) },
        undo: () => undo(past, future),
        redo: () => undo(future, past),
        exportWave: (audioEdit, signal) => bridge.command({ op: 'export', format: 'wav', id: song.id, revision: song.revision, audioEdit }, signal),
        waveform: (range, signal) => bridge.command({ op: 'waveform', id: song.id, revision: song.revision, ...range }, signal),
      })
    }
    install(result)
    if (prior?.draft) {
      // Older Dashboard drafts stored inserted source notes without IDs. An
      // unsaved note also needs an ID when it participates in a later source tie.
      const recover = snapshot => {
        if (![snapshot.tracks, snapshot.parts].some(items => items?.some(t => t.notes.some(n => n.id == null)))) return snapshot
        return { ...snapshot, parts: identified(snapshot.parts), tracks: snapshot.tracks.map(t => ({
          ...t, notes: t.notes.map(n => n.id != null ? n : { ...n, id: 'new:' + crypto.randomUUID(),
            port: portAt(t, n.tick) }),
        })) }
      }
      baseline = prior.baseline
      draft = recover(prior.draft)
      past = prior.past
      future = prior.future
      refused = prior.refused
      takes = prior.takes ?? null
      propertyInput = prior.propertyInput
    }
    const state = restore ?? prior?.viewport
    if (state) restoreView(state)
    else {
      render()
      drawScore()
    }
    if (propertyInput && Object.values(propertyInput.changes).includes(null))
      message(notices('숫자로 읽을 수 없던 속성은 다시 입력하세요.'))
    remember()
    if (song.kind !== 'audio') bringSounds(all().map(t => soundWith(t.channel === 9, soundAt(t, t, 0).program)))
    if (command.op !== 'open' || reload) void library()
    // Unsaved edits are kept with the song they were made on, which can have been saved elsewhere since.
    if (prior?.song || missed) void catchUp()
  }
  ui.library.onchange = () => {
    ui.libraryMenu.open = false
    const id = ui.library.value
    ui.library.value = song?.id ?? ''
    if (id) void operation(() => open({ op: 'open', id }))
  }
  // `find` gives the project to go on with, if there is one.
  async function newSong(title, guitar, find) {
    ui.libraryMenu.open = false
    const created = await operation(async () => {
      const id = await find?.()
      await open(id ? { op: 'open', id } : { op: 'new', title: title.trim() || 'Untitled', ...(guitar && { instrument: 'guitar' }) })
      if (guitar && active()) {
        view = 'score'
        ui.profile.value = 'score-tab'
        ui.snap.value = '8'
        ui.feel.value = 'straight'
        configureRhythm()
        placeEntry(0, 64, 96, 1)
        return song
      }
    })
    // The editor is inert until the operation has finished rendering.
    if (created && active() && song === created) ui.paper.focus({ preventScroll: true })
    return created
  }
  // The lesson keeps to one practice score in each browser, and does not add one to the
  // list each time. A score of the same name can be the musician's own.
  const lessonKey = 'masc.music.lesson.project'
  async function learn(step) {
    ui.manualMenu.open = false
    const practice = await newSong('따라 하기 연습', true, async () => {
      const kept = window.localStorage.getItem(lessonKey)
      if (!kept) return
      const { projects } = await bridge.command({ op: 'list' })
      return projects.find(project => project.id === kept)?.id
    })
    if (!practice || !active() || song !== practice) return
    window.localStorage.setItem(lessonKey, practice.id)
    // A later step on its own finds what the first one would have left: two notes.
    if (step && step !== steps[0].id && writable() && !track().notes.length) setNotes([67, 69].map((pitch, i) =>
      newNote(track(), { tick: 2 * i * song.ppq, duration: song.ppq, pitch, velocity: 96 })))
    lesson.start(practice.id, step)
  }
  listen(ui.learn, () => learn())
  listen(ui.startLesson, () => learn())
  for (const button of ui.manualMenu.querySelectorAll('[data-step]')) listen(button, () => learn(button.dataset.step))
  ui.newForm.onsubmit = (e) => {
    e.preventDefault()
    void newSong(ui.title.value, e.submitter === ui.createGuitar)
  }
  ui.startForm.onsubmit = (e) => {
    e.preventDefault()
    void newSong(ui.startTitle.value, e.submitter === ui.startGuitar)
  }
  function pickFile() {
    ui.file.click()
  }
  listen(ui.import, pickFile)
  listen(ui.startImport, pickFile)
  for (const trigger of [ui.midiScore, ui.startMidiScore, ui.scoreFromProject]) {
    listen(trigger, () => operation(async () => {
      if (!canTranscribe || midiScore || gpEditor) return
      const project = song && !inspecting && !ui.scoreFromProject.hidden ? { song, draft } : null
      ui.libraryMenu.open = false
      stop(false)
      notePlayer.stop()
      samples.stop()
      ui.inputTools.open = false
      const zip = await bridge.loadScoreArchive()
      if (!active()) return
      midiScore = openMidiScore(host.firstElementChild, {
        bridge, zip, current: project && (() => currentMidiScore(project.song, project.draft)),
        edit(file) {
          if (!active() || gpEditor) return
          gpEditor = showGpEditor(host.firstElementChild, {
            ...file, bridge: { ...bridge, arrangements }, zip, project: null, sourceOnly: false,
            saved() { void library() },
            closed() { gpEditor = null; if (active()) midiScore?.focus() },
          })
        },
        closed() {
          midiScore = null
          if (!active()) return
          const menu = trigger.closest('details')
          const button = menu ? menu.querySelector('summary') : trigger
          button.focus()
        },
      })
    }))
  }
  function readTab(source, name) {
    if (!active() || tabImport) return
    stop(false)
    notePlayer.stop()
    ui.libraryMenu.open = false
    tabImport = openAsciiImport(host.firstElementChild, {
      bridge, source, name,
      accept: file => operation(() => open({
        op: 'import', gpCopy: true, name: file.name, data: bridge.encode(file.bytes),
      }), true),
      closed() { tabImport = null; if (active()) ui.import.focus() },
    })
  }
  if (bridge.notationEngine) {
    ui.file.accept += ',.txt,.tab'
    ui.textTab.hidden = false
    listen(ui.textTab, () => { if (!busy) readTab('') })
  }
  const fileLifetime = new AbortController()
  let batch
  function closeImports() {
    fileLifetime.abort()
    batch?.destroy()
  }
  bridge.signal.addEventListener('abort', closeImports, { once: true })
  if (bridge.notationEngine && bridge.loadScoreArchive) {
    ui.batch.hidden = false
    listen(ui.batch, () => {
      if (!active() || batch || busy) return
      ui.libraryMenu.open = false
      batch = openBatchDialog(host.firstElementChild, {
        run: request => convertBatch(request, bridge),
        closed() {
          batch = undefined
          if (active()) ui.libraryMenu.querySelector('summary').focus()
        },
      })
    })
  }
  listen(ui.refreshLibrary, library)
  listen(ui.retryLibrary, library)
  // A CPR shown from a file can go into the library: as a new revision of the
  // Cubase project first put in under its file name, or else of the same
  // title, or as a new project. One shown from the library is already there.
  let cubaseFile = null
  async function offerLibrary(file, title) {
    cubaseFile = file
    ui.cprLibrary.hidden = ui.cprLibraryNew.hidden = true
    if (!file) return
    let projects = []
    try { ({ projects } = await bridge.command({ op: 'list' })) } catch { /* offer a new project only */ }
    if (!active() || cubaseFile !== file) return
    const cubase = projects.filter(p => p.kind === 'cubase')
    file.target = cubase.find(p => p.sourceName === file.name) ?? cubase.find(p => p.title === title) ?? null
    ui.cprLibrary.textContent = file.target ? `'${file.target.title}'의 새 리비전으로 넣기` : '라이브러리에 넣기'
    ui.cprLibrary.hidden = false
    ui.cprLibraryNew.hidden = !file.target
  }
  async function putInLibrary(asNew) {
    const file = cubaseFile, data = bridge.encode(file.bytes)
    if (asNew || !file.target) return open({ op: 'import', name: file.name, data })
    // A new revision replaces the open draft, so unsaved edits are saved first.
    if ((song?.id === file.target.id && dirty()) || bridge.recall(file.target.id)?.draft) {
      throw new Error(`'${file.target.title}'에 저장하지 않은 편집이 있습니다. 저장하거나 되돌린 뒤 다시 넣으세요.`)
    }
    const { revision } = await bridge.command({ op: 'open', id: file.target.id })
    return open({ op: 'reimport', id: file.target.id, revision, name: file.name, data })
  }
  listen(ui.cprLibrary, () => operation(async () => { await putInLibrary(false); inspecting = false; render(); drawScore() }))
  listen(ui.cprLibraryNew, () => operation(async () => { await putInLibrary(true); inspecting = false; render(); drawScore() }))
  listen(ui.cprShow, () => operation(async () => {
    const [parser, view] = await Promise.all([import('./cubase-project.mjs'), import('./cubase-arrange.mjs')])
    const bytes = Uint8Array.from(atob(song.source.data), c => c.charCodeAt(0))
    if (active()) showCubase(parser.inspectCubaseProject(bytes, song.source.name), view, null, song.kind === 'cubase' ? keptWaves(song.id) : null)
  }))
  // A library Cubase project's waveform summaries, which the host makes from
  // the audio files its clips name.
  const keptWaves = id => ({
    load: async ({ folder, file }) => {
      const { status, data } = await bridge.command({ op: 'waves', id, folder, file })
      return { status, ...(data ? { data: Uint8Array.from(atob(data), c => c.charCodeAt(0)) } : {}) }
    },
    keep: ({ folder, file }, bytes) => bridge.command({ op: 'put_waves', id, folder, file, data: bridge.encode(bytes) }),
  })
  function showCubase(doc, view, file, kept = null) {
    void offerLibrary(file, doc.name.replace(/\.cpr$/i, ''))
    notePlayer.stop()
    stop(false)
    waveEditor?.deactivate()
    inspecting = true
    ui.cprTitle.textContent = doc.name
    const fileSize = new Intl.NumberFormat(undefined, {
      style: 'unit',
      unit: 'kilobyte',
      maximumFractionDigits: 1,
    }).format(doc.byteLength / 1000)
    ui.cprInfo.textContent = [doc.application ?? 'Cubase', doc.applicationVersion, 'CPR', fileSize]
      .filter(Boolean)
      .join(' · ')
    const sections = doc.sections.length ? doc.sections : ['확인된 섹션 없음']
    ui.cprSections.replaceChildren(...sections.map((text) => {
      const li = document.createElement('li')
      li.textContent = text
      return li
    }))
    ui.cprCoverage.textContent = !doc.trackListComplete
      ? '일부 중첩 트랙의 구조를 읽지 못해 확인된 트랙만 표시합니다.'
      : !doc.timelineComplete ? '일부 이벤트(코드 트랙 등)를 읽지 못해 읽은 이벤트만 그립니다.' : ''
    ui.cprCoverage.hidden = !ui.cprCoverage.textContent
    render()
    cubaseView ??= view.arrangeView(ui.cprArrange, palette)
    cubaseView.show(doc, kept)
  }
  listen(ui.cprReturn, () => {
    inspecting = false
    render()
    drawScore()
    if (missed) void catchUp()
  })
  listen(ui.cprImport, pickFile)
  async function importGpText(name, bytes, previous) {
    if (!active()) return
    stop(false)
    notePlayer.stop()
    const textImport = openGpText(host.firstElementChild, {
      engine: bridge.notationEngine, signal: fileLifetime.signal, name, bytes, previous,
      accept: gpEncoding => open({ op: 'import', name, data: bridge.encode(bytes), gpEncoding }, { signal: fileLifetime.signal }),
    })
    await textImport.closed
  }
  listen(ui.gpTextCopy, () => operation(() => importGpText(song.source.name, decode(song.source.data), song.source)))
  ui.file.onchange = () => {
    const file = ui.file.files[0]
    ui.file.value = ''
    if (!file) return
    let cancelled = false
    void operation(async () => {
      if (/\.(?:txt|tab)$/iu.test(file.name)) {
        if (!bridge.notationEngine) throw new Error('텍스트 TAB은 악보를 표시할 수 있는 Dashboard에서 여세요.')
        const text = new TextDecoder('utf-8', { fatal: true }).decode(await file.arrayBuffer())
        readTab(text, file.name.replace(/\.[^.]+$/u, ''))
      } else if (file.name.toLowerCase().endsWith('.cpr')) {
        let parser, doc, view, bytes
        try {
          ;[parser, view] = await Promise.all([import('./cubase-project.mjs'), import('./cubase-arrange.mjs')])
          bytes = new Uint8Array(await file.arrayBuffer())
          doc = parser.inspectCubaseProject(bytes, file.name)
        } catch (error) {
          const reason = parser && error instanceof parser.CubaseProjectError ? error.code : 'read_failed'
          diagnostic('cpr_open', 'error', reason)
          throw error
        }
        if (active()) {
          showCubase(doc, view, { name: file.name, bytes })
          diagnostic('cpr_open', ...parser.openedOutcome(doc))
        }
      } else {
        try {
          const bytes = new Uint8Array(await file.arrayBuffer())
          if (!active()) return
          if (bridge.notationEngine && gpBinaryFile(file.name)) return importGpText(file.name, bytes)
          const command = { op: 'import', name: file.name }
          const powerTab = isPowerTab(file.name)
          if (powerTab) {
            const question = powerTabPreview(bridge.notationEngine, bytes)
            if (question) {
              const firstBar = await choosePowerTabBar(host.firstElementChild, { ...question, path: file.name },
                { signal: fileLifetime.signal })
              if (!active()) return
              if (!firstBar) { cancelled = true; return }
              command.firstBar = firstBar
            }
          }
          await open({ ...command, data: bridge.encode(bytes) }, powerTab ? { signal: fileLifetime.signal } : undefined)
        } catch (error) {
          if (error.status === 413 && /\.wave?$/i.test(file.name))
            throw new Error('WAV가 서버 업로드 한도를 넘었습니다. TUI의 /music에서 WAV를 연 뒤 이 라이브러리에서 다시 여세요.')
          throw error
        }
      }
    }).then(() => { if (cancelled && active()) ui.import.focus({ preventScroll: true }) })
  }
  listen(ui.reload, () => {
    if (!discard()) return
    propertyInput = propertyError = undefined
    return operation(() => open({ op: 'open', id: song.id }, { reload: true }))
  })
  function save() {
    // Don't send an older draft when an unfinished edit cannot be applied.
    if (!commitPending() || ui.save.disabled) return
    return operation(async () => {
      let result
      try {
        result = await saveProject({ op: 'save', ...body() })
      } catch (error) {
        if (!isConflict(error)) throw error
        const saved = await bridge.command({ op: 'open', id: song.id }).catch(() => { throw error })
        // The other save was taken back since. The page can try again.
        if (saved.revision === song.revision) throw error
        const here = draft, taken = active() && takeIn(saved)
        if (!taken) return
        if (dirty()) message(notices('다른 곳에서 먼저 저장했습니다. 그 위에 여기서 고친 것을 얹었으니 확인하고 다시 저장하세요.'))
        // After a save whose answer was lost, the song holds what was here, and perhaps more.
        else if (!taken.reimported && isSameState(here, draft)) message('저장했습니다.')
        else tellTaken(taken)
        return
      }
      if (active()) {
        // Saving commits this document without unloading the score or transport,
        // and leaves the way back and forth.
        const before = baseline, here = draft
        song = result
        baseline = initialDraft(result)
        draft = baseline
        refused = undefined
        changeSteps(steps => stepsAfterSave(steps, song, before, baseline, here, takes?.renamed), draft)
        render()
        remember()
        message('저장했습니다.')
      }
    })
  }
  listen(ui.save, save)
  listen(ui.scales, () => notation.openScales())
  listen(ui.copy, () => {
    const title = window.prompt('새 프로젝트 제목', song.title + ' (편집본)')?.trim()
    if (title) return operation(() => open({ op: 'save-as', ...body(), title }))
  })
  listen(ui.export, () =>
    operation(async () => {
      const audio = song.kind === 'audio'
      const f = await bridge.command({ op: 'export', format: audio ? 'wav' : 'midi', ...body() })
      if (active()) download(f, audio ? 'audio/wav' : 'audio/midi')
    }),
  )
  listen(ui.exportWave, () => {
    if (waveExport || busy || !song || song.kind === 'audio' || !commitPending()) return
    stop(false)
    notePlayer.stop()
    const original = draft
    const ranges = []
    function add(label, { startTick, endTick }) {
      ranges.push({ label, ticks: () => ({ startTick, endTick }) })
    }
    if (range) add('선택 ' + range.firstBar + '–' + range.lastBar + '마디', range)
    if (loop) add('반복 A–B', loop)
    waveExport = openWaveExport(host.firstElementChild, {
      bridge, title: song.title, tracks: all(), ranges, backing: backing.mix(),
      async performance(id) {
        if (original !== draft) throw new Error('편집 중인 악보가 바뀌었습니다. 구간과 트랙을 다시 고르세요.')
        return { bytes: await (id === undefined ? songMidi() : prepareMidi([id])) }
      },
      closed() { waveExport = null; if (active()) ui.fileMenu.querySelector('summary').focus() },
    })
  })
  listen(ui.exportGp, () => operation(async () => {
    const file = await bridge.command({ op: 'export', format: 'gp', ...body() })
    if (active()) {
      download(file, 'application/octet-stream')
      message('GP 악보를 만들었습니다. 자동화와 악기 효과는 원본 파일에 남습니다.')
    }
  }))
  listen(ui.gpEditor, () => operation(async () => {
    if (gpEditor) return
    stop(false)
    notePlayer.stop()
    ui.inputTools.open = false
    const source = song.kind === 'gp'
    const choice = lead() ?? entry
    const at = choice?.tick ?? range?.startTick ?? tick
    const trackIndex = source ? track()?.index : all().indexOf(track())
    const timingBar = meterAt(timing, at)
    const written = source ? song.bars?.findLast(b => b.tick <= at) : null
    const bar = written?.index ?? timingBar.bar - 1
    const quarters = (at - (written?.tick ?? timingBar.barStart)) / song.ppq
    const [zip, file] = await Promise.all([
      bridge.loadScoreArchive(),
      source ? notationFile(song) : bridge.command({ op: 'export', format: 'gp', ...body() }),
    ])
    if (!active()) return
    gpEditor = showGpEditor(host.firstElementChild, {
      bridge: { ...bridge, arrangements }, zip, clipboard: gpClipboard, project: source ? song : null,
      bytes: scoreSource(file.name, decode(file.data), { gpEncoding: file.gpEncoding }), title: song.title, profile: ui.profile.value,
      position: { track: trackIndex, bar, quarters, pitch: choice?.pitch }, sourceOnly: source,
      saved() { void library() },
      closed() { gpEditor = null; if (active()) ui.gpEditor.focus() },
    })
  }))
  listen(ui.original, () => {
    if (song.kind !== 'audio') return download(song.source, 'application/octet-stream')
    return operation(async () => {
      const original = await bridge.command({ op: 'export', id: song.id, revision: song.revision, format: 'original' })
      if (active()) download(original, 'audio/wav')
    })
  })
  listen(ui.play, play)
  listen(ui.stop, () => stop())
  ui.seek.oninput = () => seek(Number(ui.seek.value))
  ui.loop.title = 'A–B 반복 켜기·끄기 (피아노 롤에서 L, 악보에서 고른 곳은 Shift+L) · 피아노 롤 눈금자를 끌어 구간 지정'
  ui.loop.setAttribute('aria-keyshortcuts', 'L Shift+L')
  ui.seek.onkeydown = () => showSeek(true)
  listen(ui.loop, () => setLoop(loop ? null : bounds()))
  for (const name of ['metronome', 'countIn']) {
    listen(ui[name], () => {
      ui[name].setAttribute('aria-pressed', String(!isOn(ui[name])))
      adjust()
    })
  }
  for (const el of [ui.loopA, ui.loopB])
    el.onchange = () => {
      if (!loop) return
      try {
        setLoop(bounds())
      } catch (e) {
        writeBounds(loop)
        // Scrolling to the menu can leave the last pitch under the pointer
        // on the roll. Restore the readout with the inputs, never mid-drag.
        if (!roll.dragging()) roll.repeat(loop)
        fail(e)
      }
    }
  listen(ui.addTrack, () => {
    ui.addMenu.open = false
    const kind = ui.instrument.value,
      [name, program] = newParts[kind]
    const part = { id: crypto.randomUUID(), name, ...newPartSound(draft, kind === 'drums', program), notes: [] }
    if (lacksChannel(song, draft.parts, part))
      throw new Error(kind === 'drums' ? '이 파일에는 드럼 파트가 이미 있습니다. 그 파트에 음을 넣으세요.' : '새 파트에 쓸 MIDI 채널이 없습니다.')
    mutate((next) => {
      next.parts.push(part)
    })
    if (view === 'source') view = 'score'
    chooseTrack(part.id)
    panel.revealLast()
  })
  ui.program.onchange = () => setSound('program', ui.program.value === '' ? undefined : Number(ui.program.value))
  for (const field of ['level', 'pan']) {
    ui[field].oninput = drawSoundText
    ui[field].onchange = () => setSound(field, Number(ui[field].value))
  }
  // Where the next view opens: at what is worked on if that is on view, and otherwise
  // at the music that is. A page of the roll seldom starts with a line of the score,
  // so the way back without scrolling leads to the place that was opened. The original
  // score follows the playhead, so there the place is where that went since.
  function placeOnView() {
    if (mode === 'playing' || view === 'source' && tick !== headThen) return tick
    const seen = view === 'score' ? notation.seen()
      : view === 'roll' ? { startTick: first, endTick: first + song.ppq * span() } : null
    const edited = lead() ?? entry
    if (!seen) return edited?.tick ?? openedAt
    return [edited?.tick, range?.startTick, tick, openedAt].find(at => at >= seen.startTick && at < seen.endTick) ?? seen.startTick
  }
  // Switching tabs keeps the same arrangement, mix, timing, selection and place.
  function changeView(next, byKey = false) {
    const at = placeOnView(), edited = lead() ?? entry
    if (view === 'source' && next !== view) sourceViewport.leave()
    if (next === 'roll' && view !== next) notationView = view
    view = next
    openedAt = at
    headThen = tick
    if (view === 'roll') {
      const page = song.ppq * span()
      if (edited?.tick === at) show(at, edited.pitch)
      else if (at < first || at >= first + page) {
        first = Math.floor(at / page) * page
        showNotes(track(), first, at)
      }
    }
    showView()
    if (view === 'source') drawNotation()
    else drawRoll()
    updateTime(tick)
    if (view === 'score') {
      notation.show(at)
      ui.paper.focus({ preventScroll: true })
    } else if (view === 'source') drawScore()
    else {
      roll.focus()
      // A click keeps the tabs under the pointer. V returns to the edit.
      if (byKey && edited && edited.tick === at && mode !== 'playing') revealRoll()
    }
  }
  listen(ui.scoreView, () => changeView('score'))
  listen(ui.sourceView, () => changeView('source'))
  listen(ui.rollView, () => changeView('roll'))
  ui.profile.onchange = () => { drawScore(); drawNotation() }
  ui.paperZoom.onchange = () => { drawNotation(); ui.paper.focus({ preventScroll: true }) }
  function panRoll(beats) {
    const next = Math.max(0, first + Math.round(song.ppq * beats))
    if (next === first || !Number.isSafeInteger(next + song.ppq * span())) return
    first = next
    roll.viewport(first, high, span())
  }
  listen(ui.prev, () => panRoll(-span()))
  listen(ui.next, () => panRoll(span()))
  listen(ui.up, () => {
    high = Math.min(127, high + 12)
    drawRoll()
  })
  listen(ui.down, () => {
    high = Math.max(rows() - 1, high - 12)
    drawRoll()
  })
  ui.snap.onchange = () => {
    configureRhythm()
    drawRoll()
  }
  // In the score a rhythm also changes the picked notes, each from the note value that it has.
  ui.feel.onchange = () => {
    configureRhythm()
    drawRoll()
    if (view === 'score' && picked.length) editFromRoll(() => resizeNotes(ticks =>
      rhythmTicks(song.ppq, Number(ui.snap.options[writtenAs(ticks)]?.value), ui.feel.value) ?? ticks))
  }
  function zoomRoll(direction, fraction) {
    if (direction) {
      const index = ui.zoom.selectedIndex + direction
      if (!ui.zoom.options[index]) return
      ui.zoom.selectedIndex = index
    }
    const width = (roll.beats() ?? span()) * song.ppq
    // Keep the pointer or the visible edit at the same place on the ruler.
    // When exploring another section neither the selection nor playback
    // should pull the viewport back to a page the musician already left.
    if (fraction === undefined) {
      const at = [lead()?.tick, entry?.tick, tick].find(t => t >= first && t < first + width)
      fraction = at === undefined ? 0 : (at - first) / width
    }
    first = Math.max(0, first + Math.ceil((width - span() * song.ppq) * fraction))
    roll.viewport(first, high, span())
  }
  ui.zoom.onchange = () => zoomRoll(0)
  listen(ui.insert, () => addNote(values(), { advance: true, string: view === 'score' ? entry?.string : undefined }))
  listen(ui.rest, enterRest)
  listen(ui.setLength, () => resizeNotes(() => step()))
  listen(ui.quantize, quantizeNotes)
  listen(ui.noteDetails, inspectNote)
  listen(ui.apply, () => finishProperties(false))
  listen(ui.cancelProperties, () => finishProperties(true))
  // After a click the keyboard goes on with the score. A key that pressed the button stays
  // on it, for the next press.
  for (const [button, edit] of [[ui.delete, removeNotes], [ui.copyNotes, copySelection], [ui.cutNotes, cutSelection],
    [ui.pasteNotes, pasteNotes]]) button.onclick = event => {
    editFromRoll(edit)
    if (event.detail && view === 'score') ui.paper.focus({ preventScroll: true })
  }
  listen(ui.closeMessage, () => message(''))
  // The meter and the tempo of the selected bars, or else of the one that plays.
  listen(ui.meter, () => {
    if (busy || !track()) return
    if (!range) markRange(selectedTrack, tick, tick)
    picked = []
    entry = null
    drawRoll()
    if (!notation.openMeter()) message('이 곡의 빠르기와 박자는 편집용 MIDI 사본에서 바꿉니다.')
  })
  function undo(from, to) {
    if (!busy && from.length) {
      stopTake()
      const beyond = takes?.leaves(from.length, from === past) && takes
      if (beyond) takes = null
      const step = from.at(-1), state = step()
      if (step.movesBars) places.clear()
      to.push(stepHere(step))
      from.pop()
      takes?.stepped(step, state)
      applyDraft(state)
      // A save that waits comes in once the edit that it did not go together with is undone.
      const taken = refused?.saved && takeIn(refused.saved)
      if (taken) return tellTaken(taken)
      if (refused && !refused.saved) void catchUp()
      if (song.kind !== 'audio') refreshSound()
      const said = notices(beyond && beyond.size() > 1 && '비교를 시작하기 전의 편집으로 가서 비교를 끝냈습니다.')
      if (said || ui.message.textContent.endsWith(lackingMessage)) message(said)
    }
  }
  listen(ui.undo, () => undo(past, future))
  listen(ui.redo, () => undo(future, past))
  // Space presses the button the keyboard went to. On one that was clicked, Space plays.
  let byKeyboard = false
  const focused = (e) => { byKeyboard = e.target.matches(':focus-visible') }
  const releaseKey = e => e.target.classList.remove('ms-key-focus')
  // Firefox can still report pointer focus when Enter activates a focused toggle.
  // Know how it was pressed before turning it off can take it and its focus away.
  function activated(e) {
    if (!e.isTrusted) return
    // The chooser can keep focus across both keyboard and pointer clicks.
    if (e.target.parentElement === ui.toolChoice && e.target.matches('summary')) {
      byKeyboard = e.detail === 0
      return
    }
    const button = e.target.closest('button[aria-pressed]')
    if (!button || document.activeElement !== button) return
    byKeyboard = e.detail === 0
    button.classList.toggle('ms-key-focus', byKeyboard)
    if (byKeyboard) button.addEventListener('blur', releaseKey, { once: true })
  }
  host.addEventListener('focusin', focused)
  host.addEventListener('click', activated, true)
  async function saveByKey(target) {
    const id = song.id
    await save()
    // Making the editor inert while saving can move focus back to the page.
    if (active() && !busy && song?.id === id && document.activeElement === document.body &&
        host.contains(target)) target.focus({ preventScroll: true })
  }
  function showManual(open) {
    const inside = ui.manualMenu.contains(document.activeElement)
    ui.manualMenu.open = open
    if (!open && inside) ui.manualMenu.querySelector('summary').focus()
  }
  // After most clicks nothing here holds the focus. Then something around the Studio gets the keys:
  // the part of the page that it is in, or the page itself.
  const hears = (e) => (host.contains(e.target) || e.target.contains(host)) && !e.isComposing &&
    !document.querySelector('dialog[open], [role="dialog"][aria-modal="true"]')
  // One press of Escape takes back one thing, however long the key is held. The manual lies over
  // the score, so it goes before a selection does. A menu that has the focus closes itself.
  function takeBack(e) {
    if (e.key !== 'Escape' || !hears(e)) return
    const menu = e.target.closest('.ms-popover[open], .ms-context-menu')
    const closesManual = ui.manualMenu.open && (!menu || menu === ui.manualMenu)
    if (!e.repeat && !closesManual) return
    e.preventDefault()
    e.stopPropagation()
    if (!e.repeat) showManual(false)
  }
  document.addEventListener('keydown', takeBack, true)
  function keys(e) {
    if (e.defaultPrevented || !e.target?.matches || !hears(e)) return
    const alone = !(e.shiftKey || e.ctrlKey || e.altKey || e.metaKey)
    const typing = e.target.matches('textarea, input:not([type=range])') || e.target.isContentEditable
    // It opens beside the score, which keeps the keyboard.
    if (e.key === '?' && !typing && !(e.ctrlKey || e.altKey || e.metaKey)) {
      e.preventDefault()
      if (!e.repeat) showManual(!ui.manualMenu.open)
      return
    }
    if (!song || inspecting) return
    const property = fields.some(name => e.target === ui[name])
    const editor = e.target === ui.paper || ui.roll.contains(e.target)
    const free = !busy && !e.repeat && !held.size && !roll.dragging()
    if ((e.ctrlKey || e.metaKey) && !e.altKey && !e.shiftKey && keyName(e) === 's' &&
        host.contains(e.target) && (!typing || property)) {
      e.preventDefault()
      if (free) void saveByKey(e.target).catch(fail)
      return
    }
    if (property && alone && !ui.apply.disabled && (e.key === 'Enter' || e.key === 'Escape')) {
      e.preventDefault()
      if (free) finishProperties(e.key === 'Escape')
      return
    }
    // Fields that take text keep these keys for it. A slider does not.
    if (typing) return
    if (editor && e.key === 'F10' && e.altKey && !e.shiftKey && !e.ctrlKey && !e.metaKey) {
      e.preventDefault()
      if (free) focusTools(e.target)
      return
    }
    if (alone && keyName(e) === 'v' && song.kind !== 'audio' && track() && !e.target.matches('select')) {
      e.preventDefault()
      if (free) changeView(view !== 'roll' ? 'roll' : ui.sourceView.hidden ? 'score' : notationView, true)
      return
    }
    const lane = e.target.matches('canvas[data-range]') && ui.tracks.contains(e.target)
    const take = song.kind !== 'audio' && alone && !e.target.matches('select') && takeNames[takeKeys.indexOf(keyName(e))]
    if (take && (takes || take === 'B' && (editor || lane) && track() && writable() && (range || picked.length))) {
      e.preventDefault()
      if (free && notation.finishEntry()) editFromRoll(() => {
        if (!takes) return compareBars(take)
        chooseTake(take)
        if (ui.takes.contains(e.target) || lane) focusEditor()
      })
      return
    }
    if (editor && alone && keyName(e) === 'i') {
      e.preventDefault()
      if (free) inspectNote()
      return
    }
    if (song.kind !== 'audio' && alone && keyName(e) === 'j' && view !== 'source' &&
        (editor || lane) && places.next(selectedTrack, range, picked)) {
      e.preventDefault()
      if (free) editFromRoll(jumpCopy)
      return
    }
    if (song.kind !== 'audio' && alone && keyName(e) === 'k' && arrangements?.question && bridge.keeperAccess?.list &&
        (editor || e.target === ui.score || lane || ui.takes.contains(e.target))) {
      e.preventDefault()
      if (!free) return
      notation.ask()
      return
    }
    if (song.kind !== 'audio' && !e.ctrlKey && !e.metaKey && !e.altKey && keyName(e) === 'l' &&
        (editor || lane)) {
      e.preventDefault()
      if (free) {
        if (e.shiftKey) repeatSelection()
        else ui.loop.click()
      }
      return
    }
    if (e.key === 'Escape' && alone && song.kind !== 'audio' && !busy &&
        !e.target.closest('select, [contenteditable="true"], details[open]') && (range || picked.length || entry)) {
      e.preventDefault()
      clearSelection()
      return
    }
    if (e.code === 'Space' && alone) {
      // Escape can close a menu while its summary already has focus.
      // There is then no new focusin to mark the switch to the keyboard.
      if (e.target.matches('summary[data-key-focus]') || (byKeyboard && e.target.matches('button, select, summary'))) return
      e.preventDefault()
      // A key that is held down comes again and again.
      if (e.repeat) return
      if (song.kind === 'audio') waveEditor.toggle()
      else play()
    }
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'z') {
      e.preventDefault()
      e.shiftKey ? undo(future, past) : undo(past, future)
    }
  }
  // Handle focused controls after the canvas, before document shortcuts
  // such as Dashboard's I for incidents. A click can also leave the page
  // itself focused, in which case the transport still needs Space.
  const around = e => { if (e.target !== host && e.target.contains?.(host)) keys(e) }
  // The Dashboard was there first and has B for its menu. While bars are compared the versions have it.
  const aroundFirst = e => { if (takes && takeKeys.includes(keyName(e))) around(e) }
  host.addEventListener('keydown', keys)
  document.addEventListener('keydown', aroundFirst, true)
  document.addEventListener('keydown', around)
  const stopWatchingWidth = watchScoreWidth(ui.score, () => written?.width, () => {
    written = undefined
    drawScore()
  })
  function repaintTheme() {
    if (!active()) return
    // One preference update can set the palette ID and all its inline
    // colours together. Read the result once, after the DOM writes.
    const next = studioPalette(host)
    if (Object.keys(next).every(key => key === 'tracks'
      ? next.tracks.every((value, i) => value === colors.tracks[i])
      : next[key] === colors[key])) return
    colors = next
    arrangement.repaint()
    roll.repaint()
    waveEditor?.repaint()
    cubaseView?.repaint()
    drawScore()
    midiScore?.repaint()
    gpEditor?.repaint()
  }
  // A second tab can replace the colours of the same palette. A contrast
  // change can hide just the picture. Neither needs to change the preset.
  const theme = new MutationObserver(repaintTheme)
  theme.observe(document.documentElement, {
    attributes: true,
    attributeFilter: ['data-theme', 'data-theme-preset', 'data-dashboard-look', 'data-local-palette', 'data-accent', 'data-contrast', 'style'],
  })
  const contrast = window.matchMedia?.('(prefers-contrast: more)')
  contrast?.addEventListener('change', repaintTheme)
  render()
  void library()
  const unfollow = bridge.follow?.(() => void catchUp())
  const project = bridge.project ?? bridge.lastProject
  const bringNewParts = () => bringSounds(Object.entries(newParts).map(([kind, [, program]]) => soundWith(kind === 'drums', program)))
  if (project) {
    const request = new AbortController()
    initialOpen = request
    void open({ op: 'open', id: project }, { signal: request.signal })
      .catch(error => { if (active() && !request.signal.aborted) fail(error) })
      .finally(() => {
        if (initialOpen === request) initialOpen = null
        if (active()) bringNewParts()
      })
  } else bringNewParts()
  const focusTools = toolChoice(ui.toolChoice, host.querySelector('.music-studio'), bridge.buttons)
  const releaseMenus = keepMenusInside(host.querySelector('.music-studio'))
  return () => {
    remember()
    disposed = true
    currentGp = previousGp = undefined
    unfollow?.()
    host.removeEventListener('pointerdown', press, true)
    window.removeEventListener('pointerup', release, true)
    window.removeEventListener('pointercancel', release, true)
    window.removeEventListener('pointermove', move, true)
    cancelInitialOpen()
    libraryRequest?.abort()
    accessPanel?.select(undefined)
    proposals?.close()
    inputs.destroy()
    waveExport?.destroy()
    tabImport?.destroy()
    bridge.signal.removeEventListener('abort', closeImports)
    closeImports()
    gpEditor?.destroy()
    midiScore?.destroy()
    printing.destroy()
    pointed.destroy()
    notation.destroy()
    owner++
    stopWatchingWidth()
    releaseMenus()
    sourceViewport.clear()
    theme.disconnect()
    contrast?.removeEventListener('change', repaintTheme)
    arrangement.close()
    panel.close()
    stopObservingGestures()
    window.removeEventListener('beforeunload', beforeUnload)
    stop(false)
    playback.close()
    backing.destroy()
    for (const one of [player, notePlayer, takePlayer, samples]) one?.close()
    waveEditor?.close()
    cubaseView?.close()
    preparePositions()
    roll.close()
    host.removeEventListener('focusin', focused)
    host.removeEventListener('click', activated, true)
    document.removeEventListener('keydown', takeBack, true)
    host.removeEventListener('keydown', keys)
    document.removeEventListener('keydown', aroundFirst, true)
    document.removeEventListener('keydown', around)
    host.replaceChildren()
  }
}
