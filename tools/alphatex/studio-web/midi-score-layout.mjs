export function midiScoreLayout(host) {
  const dialog = host.ownerDocument.createElement('dialog')
  dialog.className = 'ms-midi-score'
  dialog.setAttribute('role', 'dialog')
  dialog.setAttribute('aria-modal', 'true')
  dialog.setAttribute('aria-label', 'MIDI에서 악보 만들기')
  dialog.innerHTML = `
    <header>
      <h3>MIDI에서 악보 만들기</h3>
      <button data-midi="project">작업 중인 곡</button>
      <button data-midi="browse">MIDI 파일 선택</button>
      <input data-midi="file" type="file" accept=".mid,.midi,.rmi,.rmid" hidden>
      <button data-midi="close">닫기</button>
    </header>
    <div class="ms-midi-title">
      <strong data-midi="title"></strong>
      <label hidden>패턴<select data-midi="pattern"></select></label>
      <span data-midi="info"></span>
    </div>
    <div class="ms-midi-body">
      <div class="ms-midi-settings" data-midi="settings" hidden>
        <div class="ms-midi-scope">
          <button data-midi="all">전체 선택</button>
          <button data-midi="none">해제</button>
          <output data-midi="count"></output>
        </div>
        <div data-midi="lines" aria-label="채널 선택과 트랙 합치기"></div>
        <p>같은 트랙으로 합치면 그 트랙의 악기와 리듬 설정을 따릅니다.</p>
        <fieldset>
          <legend>원곡에서 가져오기</legend>
          <div class="ms-midi-flags">
            <label><input type="checkbox" data-midi="meter">박자표</label>
            <label><input type="checkbox" data-midi="key">MIDI 조표</label>
            <label><input type="checkbox" data-midi="tempo">템포</label>
          </div>
          <small>끄면 각각 4/4, 다장조, 120 BPM을 씁니다. 직접 지정한 구간의 조성은 남습니다.</small>
        </fieldset>
        <fieldset data-midi="track">
          <legend data-midi="trackTitle"></legend>
          <label>이름<input type="text" data-midi="name"></label>
          <label>악기<select data-midi="program"></select></label>
          <label>보표<select data-midi="staff">
            <option value="auto">악기와 원래 설정에 맞춤</option>
            <option value="tab">현악기 · 오선보와 TAB</option>
            <option value="treble">높은음자리표</option>
            <option value="bass">낮은음자리표</option>
          </select></label>
          <div data-midi="strings" hidden>
            <label>조율<select data-midi="tuning"></select></label>
            <div class="ms-midi-flags">
              <label>카포<input type="number" min="0" data-midi="capo"></label>
              <label>프렛 수<input type="number" min="1" data-midi="frets"></label>
            </div>
          </div>
          <label>시간 격자<select data-midi="grid"></select></label>
          <div class="ms-midi-flags">
            <label><input type="checkbox" data-midi="voices">성부 나누기</label>
            <label><input type="checkbox" data-midi="dotted">점음표</label>
            <label><input type="checkbox" data-midi="triplets">셋잇단음표</label>
            <label><input type="checkbox" data-midi="extend">다음 음까지 늘이기</label>
          </div>
          <button data-midi="same">선택한 트랙에 이 리듬 설정 적용</button>
        </fieldset>
      </div>
      <section class="ms-midi-preview" aria-label="악보 미리보기">
        <div class="ms-midi-scope">
          <strong data-midi="target"></strong>
          <button type="button" data-midi="focus" aria-pressed="false" disabled>악보만</button>
          <select data-midi="profile" aria-label="미리보기 형식">
            <option value="score-tab">오선보 + TAB</option><option value="score">오선보</option><option value="tab">TAB</option>
          </select>
        </div>
        <div class="ms-score" data-midi="paper" tabindex="0" aria-label="선택 트랙의 GP 악보"></div>
        <div class="ms-midi-recovery" data-midi="recovery" hidden>
          <div>
            <button type="button" class="ms-primary" data-midi="rebuild">이전 설정으로 악보 다시 만들기</button>
            <details data-midi="reason"><summary>읽기 오류 자세히 보기</summary><p data-midi="cause"></p></details>
          </div>
        </div>
        <details data-midi="differences" hidden>
          <summary data-midi="summary"></summary>
          <div data-midi="changed"></div>
        </details>
        <div class="ms-midi-scope">
          <button data-midi="original" disabled>A · 원래 연주</button>
          <button data-midi="converted" disabled>B · 악보 연주</button>
          <button data-midi="stop" disabled>정지</button>
          <output data-midi="playing"></output>
        </div>
      </section>
    </div>
    <footer>
      <div>
        <div role="status" data-midi="status"></div>
        <small>음색 변화와 페달, 피치 벤드는 MIDI에 남습니다. 사본 저장 전에는 라이브러리에 쓰지 않습니다.</small>
      </div>
      <button data-midi="download" disabled>GP 받기</button>
      <button class="ms-primary" data-midi="edit" disabled>GP 사본 편집</button>
    </footer>`
  const ui = Object.fromEntries([...dialog.querySelectorAll('[data-midi]')].map(el => [el.dataset.midi, el]))
  host.append(dialog)
  return { ui, dialog }
}
