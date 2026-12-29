import { scaleLabel } from './scale-names.mjs'
import { passageMap } from './passage-map.mjs'

const chordBasis = { given: '지정', written: 'GP 코드', held: '동시에 울리는 음', collection: '구간의 음 모음' }

export function chordText({ chord, source }) {
  return chord ? chord.symbol + ' (' + chordBasis[source] + ')' : '코드 미정'
}

export function scaleText({ selected, scale, scaleSource }) {
  const origin = selected ? ' 지정' : scaleSource === 'written' ? ' (GP 조표)' : ' 후보'
  return scale ? scale.tonic + ' ' + scaleLabel(scale.scale) + origin : '음계 미정'
}

function resolutions({ tensions }) {
  return tensions.map(t => t.name + ' → ' + t.resolves).join(', ')
}

export function tensionText(harmony) {
  return harmony.tensions.length ? '코드톤보다 반음 위 · 오래 머물 때 주의 ' + resolutions(harmony) : ''
}

function choice({ measure, harmony, partial, ahead, index, shared }, select) {
  const button = document.createElement('button')
  button.type = 'button'
  button.dataset.measureTick = measure.startTick
  const title = document.createElement('strong')
  const numbered = measure.bar + '마디'
  const visit = index + 1 !== measure.bar ? '연주 순서 ' + (index + 1) : ''
  title.textContent = [ahead ? '다음 ' + numbered : numbered, visit, partial ? '일부' : '', harmony.selected?.label]
    .filter(Boolean).join(' · ')
  button.append(title)
  function line(content, role) {
    const detail = document.createElement('span')
    detail.textContent = content
    detail.className = role
    button.append(detail)
  }
  line(chordText(harmony) + ' · ' + scaleText(harmony), 'ms-bar-harmony')
  if (harmony.mixed) line('마디 안에서 바뀜', 'ms-bar-caution')
  if (harmony.tensions.length) line('주의 ' + resolutions(harmony), 'ms-bar-caution')
  if (shared) line('다음과 공통 ' + (shared.join(' · ') || '없음'), 'ms-bar-shared')
  button.onclick = () => select(measure)
  return button
}

// The map only holds references to the open selection. Dropping it on a
// move also prevents a detached button from seeking in a different score.
export function passagePanel(host, { read, select }) {
  host.className = 'ms-scale-finder ms-passage-map'
  host.innerHTML = `<summary>마디별 비교</summary>
    <div class="ms-passage-body">
      <p>각 마디에서 선택한 첫 위치를 비교합니다. 마디를 누르면 그 마디 전체를 선택합니다.</p>
      <div class="ms-passage-bars"></div>
      <footer><button type="button">이전 쪽</button><output></output><button type="button">다음 쪽</button></footer>
    </div>`
  const summary = host.querySelector('summary')
  const bars = host.querySelector('.ms-passage-bars')
  const nav = host.querySelector('footer')
  const [back, forward] = nav.querySelectorAll('button')
  const scope = nav.querySelector('output')
  let map, number

  function turn(page) {
    const shown = map
    const choices = shown.page(page).map(row => choice(row, measure => {
      if (!host.open || shown !== map || page !== number) return
      if (select(measure)) {
        clear()
        summary.focus()
      }
    }))
    bars.replaceChildren(...choices)
    number = page
    scope.textContent = (page + 1) + ' / ' + shown.pages
    back.disabled = page === 0
    forward.disabled = page === shown.pages - 1
    nav.hidden = shown.pages === 1
  }
  function clear() {
    if (host.open) host.open = false
    map = undefined
    if (bars.firstChild) bars.replaceChildren()
  }
  function draw(page) {
    if (!host.open) return
    try {
      if (!map) map = passageMap(read())
      turn(page)
    } catch (error) {
      map = undefined
      bars.textContent = error.message
      nav.hidden = true
    }
  }
  host.ontoggle = () => {
    if (host.open) draw(0)
    else clear()
  }
  back.onclick = () => draw(number - 1)
  forward.onclick = () => draw(number + 1)
  return clear
}
