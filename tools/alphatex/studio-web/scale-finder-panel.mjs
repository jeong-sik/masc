import { makeOption } from './gp-option.mjs'
import { scaleOf, tonics } from './harmony.mjs'
import { customScale, steps } from './scale-formula.mjs'
import { findScales, fitScale, outsideScale, playableOctave, scaleCounts, scaleSteps } from './scale-finder.mjs'
import { writeLabel } from './studio-labels.mjs'

// Keep the one user-defined formula available alongside the named scales.
// A new passage can replace it without growing the list on every redraw.
export function selectScale(select, value) {
  const option = select.querySelector('[data-formula]')
  if (option && option.value !== value) option.remove()
  if (customScale(value) && option?.value !== value) {
    const custom = makeOption('직접 구성 · ' + value, value)
    custom.dataset.formula = ''
    select.append(custom)
  }
  select.value = value
}

const same = (a, b) => a.tonic === b?.tonic && a.scale === b.scale
const percent = new Intl.NumberFormat('ko-KR', { style: 'percent', maximumFractionDigits: 1 })

export function scaleFinder(panel, { audition, stop, change, stage }) {
  panel.innerHTML = `<summary>음계 찾기 · 직접 구성</summary>
    <div class="ms-finder-body">
      <div class="ms-finder-options">
        <label>대상<select data-find="part"><option value="all">전체 합주</option><option value="track">현재 보표</option></select></label>
        <label>으뜸음<select data-find="tonic"><option value="">모두</option></select></label>
        <label>음계 검색<input data-find="search" type="search" placeholder="장음계, minor…" autocomplete="off"></label>
      </div>
      <label>일치하는 음표 수 순<select data-find="matches"></select></label>
      <output role="status" data-find="summary"></output>
      <div class="ms-scale-steps" data-find="intervals" role="group" aria-label="음계에 넣을 음정"></div>
      <div data-find="gaps"></div>
      <div data-find="outside"></div>
      <div class="ms-finder-actions">
        <button type="button" data-find="listen">음계 듣기</button>
        <button type="button" data-find="stop">정지</button>
        <button type="button" data-find="use" class="ms-primary">지정 칸에 담기</button>
        <button type="button" data-find="close">닫기</button>
      </div>
      <span data-find="notice"></span>
    </div>`
  const ui = Object.fromEntries([...panel.querySelectorAll('[data-find]')].map(el => [el.dataset.find, el]))
  ui.tonic.append(...tonics.map(name => makeOption(name, name)))
  let state, scope, pool, selected, pitches, initial, rows = []
  const switches = steps.map((degree, index) => {
    const button = document.createElement('button')
    button.type = 'button'
    button.dataset.degree = degree
    button.disabled = !index
    button.onclick = () => {
      if (!state || !panel.open) return
      const active = switches.filter(b => b === button ? b.getAttribute('aria-pressed') !== 'true' : b.getAttribute('aria-pressed') === 'true')
      const tonic = ui.tonic.value || selected?.tonic || initial?.tonic || 'C'
      if (!ui.tonic.value) {
        ui.tonic.value = tonic
        rank(selected)
      }
      const scale = active.map(b => b.dataset.degree).join(' ')
      stop()
      if (!customScale(scale)) {
        button.setAttribute('aria-pressed', 'false')
        display(null)
      } else display(scaleOf({ tonic, scale }))
      change()
    }
    ui.intervals.append(button)
    return button
  })

  function display(scale) {
    selected = scale
    pitches = scale && playableOctave(scale, state.instrument, state.entry?.pitch)
    ui.listen.disabled = !audition || !pitches || state.busy || state.playing
    ui.stop.disabled = !audition || state.playing
    ui.use.disabled = !scale || state.busy || state.playing || state.canSetSection === false
    ui.matches.selectedIndex = rows.findIndex(row => same(row.scale, scale))
    ui.intervals.hidden = !scale && !rows.length
    if (!scale) {
      writeLabel(ui.summary, rows.length ? '으뜸음 외에 한 음 이상을 고르세요.' : '검색 조건에 맞는 음계가 없습니다.')
      writeLabel(ui.gaps, '')
      writeLabel(ui.outside, '')
      writeLabel(ui.notice, '')
      return
    }
    const { hits, total } = fitScale(pool, scale)
    const match = total ? hits + '/' + total + '음 · ' + percent.format(hits / total) :
      '음표가 없어 일치율을 계산하지 않았습니다.'
    writeLabel(ui.summary, scale.tonic + ' ' + scale.scale + ' · ' + match)
    const { root, gaps, offsets } = scaleSteps(scale)
    const tones = new Map(offsets.map((step, i) => [step, scale.notes[i].name]))
    for (const [index, button] of switches.entries()) {
      const tone = tones.get(index)
      const count = pool.counts[(root + index) % steps.length]
      writeLabel(button, steps[index] + (tone ? ' ' + tone : ''))
      button.setAttribute('aria-pressed', String(!!tone))
      button.title = index + '반음 · 구간에서 ' + count + '회'
    }
    writeLabel(ui.gaps, '반음 간격 · ' + gaps.join(' → '))
    const extra = outsideScale(pool, scale).map(({ name, count }) => name + ' ' + count + '회')
    writeLabel(ui.outside, total ? '음계 밖 · ' + (extra.join(', ') || '없음') : '')
    writeLabel(ui.notice, [pool.distinct === 1 && '한 종류의 음만으로는 조성을 알기 어렵습니다.',
      !pitches && '이 악기의 음역 안에서 한 옥타브를 연주할 수 없습니다.',
      state.canSetSection === false && 'Studio 사본에서 구간을 지정할 수 있어요.',
    ].filter(Boolean).join(' '))
  }

  function rank(preferred) {
    pool = scaleCounts(ui.part.value === 'track' ? [state.track] : state.tracks, state.range)
    rows = findScales(pool, ui.tonic.value, ui.search.value)
    ui.matches.replaceChildren(...rows.map(({ scale, hits, total }, index) =>
      makeOption((total ? hits + '/' + total + ' · ' : '') + scale.tonic + ' ' + scale.scale, index)))
    ui.matches.disabled = !rows.length
    const direct = preferred && customScale(preferred.scale) && !ui.search.value
    const choice = direct ? preferred : rows.find(row => same(row.scale, preferred))?.scale
    display(choice ?? rows[0]?.scale ?? null)
  }

  ui.search.oninput = ui.part.onchange = ui.tonic.onchange = event => {
    if (!state || !panel.open) return
    stop()
    const handBuilt = event.target !== ui.search && selected && customScale(selected.scale)
    if (handBuilt) ui.search.value = ''
    rank(handBuilt ? scaleOf({ tonic: ui.tonic.value || selected.tonic, scale: selected.scale }) : null)
    change()
  }
  ui.matches.onchange = () => {
    if (!state || !panel.open) return
    stop()
    display(rows[ui.matches.selectedIndex]?.scale ?? null)
    change()
  }
  ui.listen.onclick = () => {
    if (state && panel.open && !ui.listen.disabled) audition(pitches)
  }
  ui.stop.onclick = stop
  ui.close.onclick = () => { panel.open = false }
  ui.use.onclick = () => {
    if (state && panel.open && !ui.use.disabled) stage(selected)
  }
  panel.ontoggle = () => {
    if (!panel.open) { stop(); scope = undefined }
    change()
  }

  return {
    update(next, current) {
      if (!panel.open) return null
      const key = JSON.stringify([next.song.id, next.track.id, next.range.startTick, next.range.endTick])
      initial = current
      if (key !== scope) {
        scope = key
        state = next
        ui.search.value = ''
        ui.tonic.value = ''
        rank(current)
      } else if (state !== next) {
        const recalculate = state.tracks !== next.tracks || state.track !== next.track || state.song.revision !== next.song.revision
        state = next
        if (recalculate) rank(selected)
        else display(selected)
      }
      return selected
    },
    clear() {
      scope = state = initial = pool = selected = pitches = undefined
      rows = []
      panel.open = false
    },
  }
}
