import { filters, originalSound } from './backing-sound.mjs'
import { waveWidth } from './backing-track-grid.mjs'

export const initialVolume = 65

export function backingControls(ui, pane) {
  const panel = document.createElement('details')
  panel.className = pane ? 'ms-backing' : 'ms-popover ms-backing'
  if (!pane) panel.dataset.el = 'backing'
  panel.innerHTML = `
    <summary>반주</summary>
    <div>
      <h4>내 기기에서 반주 맞추기</h4>
      <p>다른 곡을 열면 반주를 비웁니다. 파일과 조절 값은 서버에 보내지 않습니다.</p>
      <div class="ms-backing-row">
        <input type="file" accept="audio/*" aria-label="반주 파일" data-backing="file">
        <button type="button" data-backing="remove" disabled>분리</button>
      </div>
      <div class="ms-backing-actions">
        <button type="button" data-backing="embedded" hidden>GP 내장 반주 열기</button>
        <button type="button" data-backing="extract" hidden>내장 원본 추출</button>
      </div>
      <output data-backing="name"></output>
      <div role="alert"></div>
      <section hidden>
        <div class="ms-backing-row">
          <label>음량<input type="range" min="0" max="100" value="${initialVolume}" data-backing="volume"></label>
          <output data-backing="level"></output>
          <button type="button" data-backing="mute" aria-pressed="false">음소거</button>
          <button type="button" data-backing="solo" aria-pressed="false">반주만</button>
        </div>
        <svg viewBox="0 0 ${waveWidth} 64" preserveAspectRatio="none" data-backing="wave"
             role="img" aria-label="반주 파형과 동기화점">
          <path data-backing="peaks" />
          <path data-backing="marks" />
          <line data-backing="cursor" y1="0" y2="64" visibility="hidden" />
        </svg>
        <div class="ms-backing-actions">
          <button type="button" data-backing="undo">되돌리기</button>
          <button type="button" data-backing="redo">다시 실행</button>
          <span>동기화점 · 반주 구간 · 소리</span>
        </div>
        <form data-backing="sound">
          <label>반주 시작 (초)<input data-backing="inSeconds" type="number" min="0" step="any" required></label>
          <label>반주 끝 (초)<input data-backing="outSeconds" type="number" min="0" step="any" required></label>
          <label>속도를 바꿀 때<select data-backing="mode">
            <option value="tape">음높이도 변경</option><option value="elastic">음높이 유지</option>
          </select></label>
          <label>좌우 (왼쪽 −100 ~ 오른쪽 100)<input data-backing="pan" type="number" min="-100" max="100" step="any" required></label>
          <label>조율 (반음)<input data-backing="semitones" type="number" step="1" min="-12" max="12" required></label>
          <label>미세 조율 (센트)<input data-backing="cents" type="number" min="-99.999" max="99.999" step="any" required></label>
          <label>주파수 필터<select data-backing="filter"></select></label>
          <label>저음 (dB)<input type="number" data-backing="bass" min="-12" max="12" step="any" required></label>
          <label>중음 (dB)<input type="number" data-backing="mid" min="-12" max="12" step="any" required></label>
          <label>고음 (dB)<input type="number" data-backing="treble" min="-12" max="12" step="any" required></label>
          <button type="submit" class="ms-primary" data-backing="applySound">구간과 소리 적용</button>
          <button type="button" data-backing="dry">원래 구간과 소리</button>
        </form>
        <p>음높이를 유지할 때 한 옥타브 안에서 조율할 수 있습니다. 짧은 반복이나 타격음은 다르게 들릴 수 있습니다.</p>
        <h4>악보와 동기화</h4>
        <p>연주 순서로 마디를 셉니다. 0%는 첫 박, 50%는 마디의 절반입니다. 같은 위치에 적용하면 파일 시각만 바뀝니다.</p>
        <form novalidate data-backing="point">
          <label>마디 (연주 순서)<input type="number" min="1" value="1" data-backing="bar"></label>
          <label>마디 안 위치 (%)<input type="number" min="0" step="any" value="0" data-backing="percent"></label>
          <label>파일 시각 (초)<input type="number" step="0.001" value="0" data-backing="seconds"></label>
          <button type="button" data-backing="current">현재 마디</button>
          <button type="button" data-backing="here" title="재생 위치 또는 선택한 박의 시작">현재 위치</button>
          <button type="submit" class="ms-primary" data-backing="apply">동기화점 적용</button>
        </form>
        <p>첫 시작점의 파일 시각을 음수로 지정하면 그만큼 반주를 늦게 시작합니다.</p>
        <div data-backing="list"></div>
        <button type="button" data-backing="reset">시작점과 동기화점 초기화</button>
        <h4>내 기기에 저장</h4>
        <div class="ms-backing-actions">
          <button type="button" data-backing="saveSettings">반주 설정 저장</button>
          <button type="button" data-backing="openSettings">설정 불러오기</button>
          <input type="file" accept=".json,application/json" aria-label="반주 설정 JSON" data-backing="settingsFile" hidden>
        </div>
        <p>설정 파일에는 음원이 없습니다. 같은 녹음을 열고 설정을 불러오세요.</p>
        <div data-backing="gp" hidden>
          <p>원본 GP의 기보에 반주 원본 전체와 동기화점을 넣어 새 파일로 저장합니다.
            잘라 둔 앞뒤 소리도 포함합니다. Studio의 소리 설정과 편집은 따로 저장하세요.</p>
          <button type="button" data-backing="embed">반주 파일 전체를 담은 GP 내려받기</button>
        </div>
      </section>
    </div>`
  if (pane) {
    panel.querySelector('p').textContent = '이 편집 창에서만 사용합니다. 반주를 파일에 담으려면 직접 선택하세요.'
    panel.querySelector('[data-backing=gp] p').textContent =
      '지금 편집한 악보에 반주 파일 전체와 동기화점을 넣습니다. 잘라 둔 소리도 포함합니다. 음량과 필터는 따로 저장하세요.'
    panel.open = true
    pane.append(panel)
  } else ui.loop.closest('.ms-loop').after(panel)
  const field = key => panel.querySelector('[data-backing="' + key + '"]')
  for (const { label, value } of filters) {
    const item = document.createElement('option')
    item.value = value
    item.textContent = label
    field('filter').append(item)
  }
  const tune = () => {
    field('semitones').disabled = field('cents').disabled = field('mode').value === 'tape'
  }
  field('mode').onchange = tune
  function paint(settings) {
    const { cents, pan, solo } = settings
    field('solo').setAttribute('aria-pressed', String(solo))
    for (const key of ['inSeconds', 'outSeconds', 'bass', 'mid', 'treble', 'filter', 'mode'])
      field(key).value = String(settings[key])
    field('pan').value = String(pan * 100)
    field('semitones').value = String(Math.trunc(cents / 100))
    field('cents').value = String(cents % 100)
    tune()
  }
  function read({ duration, settings }) {
    const mode = field('mode').value
    const value = key => field(key).valueAsNumber
    return { ...originalSound(duration), mode, solo: settings.solo, pan: value('pan') / 100,
      inSeconds: value('inSeconds'), outSeconds: value('outSeconds'),
      cents: mode === 'elastic' ? value('semitones') * 100 + value('cents') : 0,
      filter: field('filter').value, bass: value('bass'), mid: value('mid'), treble: value('treble') }
  }
  return { panel, field, paint, read }
}
