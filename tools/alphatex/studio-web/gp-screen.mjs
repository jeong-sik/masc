import { scoreDesign } from './gp-design-panel.mjs'
import { stylesheetPanel } from './gp-stylesheet-panel.mjs'
import { ConcertKeyError, concertPlan } from './gp-concert.mjs'
import { groupsEnabled, hasRestCues } from './gp-rest-groups.mjs'
import { groupedRests, setGroupedRests } from './gp-track-views.mjs'

// These settings are local to an editing window. A visible part can be
// muted, a hidden one can still sound, and neither choice edits a GP file.
const barsPerLine = ['auto', 'source', '1', '2', '3', '4', '6', '8', '12', '16']
const zooms = [40, 50, 67, 75, 90, 100, 110, 125, 150, 175, 200, 250, 300]
const defaults = () => ({ zoom: 100, flow: 'page', parts: 'active', layout: 'auto', tabRhythm: 'Automatic',
  chosen: new Set(), numbers: true, follow: true, cursor: 'smooth', design: false, concert: false, expandRests: false })
const option = (value, label) => {
  const item = document.createElement('option')
  item.value = String(value)
  item.textContent = label
  return item
}

export function screenTracks(order, current, { parts, chosen }) {
  if (parts === 'active') return [current]
  return order.flatMap((id, i) => i === current || parts === 'all' || chosen.has(id) ? [i] : [])
}

const identities = tree => tree.order.map(id => tree.parts.get(id))

export function showsTab(staff, profile) {
  return (profile === 'score-tab' || profile === 'tab') &&
    !!staff?.isStringed && !staff.isPercussion && !!staff.showTablature
}

// alphaTab filters the staff's own notation flags by the chosen profile.
// A profile can be offered for the ensemble even when it skips one staff.
export function showsStaff(staff, profile) {
  if (profile === 'score') return staff.showStandardNotation
  const tab = showsTab(staff, profile)
  if (profile === 'tab') return tab
  if (profile === 'score-tab') return tab || staff.showStandardNotation || staff.showNumbered || staff.showSlash
  throw new Error('악보에 표시할 표기를 선택하세요.')
}

function needsGuide(staff) {
  // Numbered and slash renderers expose only the first note of voice 1.
  // Inspect the whole staff so a click can reach a previously hidden note.
  if (staff.showStandardNotation || showsTab(staff, 'score-tab') || !(staff.showNumbered || staff.showSlash)) return false
  return staff.bars.some(bar => bar.isMultiVoice || bar.voices[0]?.beats.some(beat => beat.notes.length > 1))
}

function displayNotation(engine, source, tracks, profile, expandRests, project) {
  const visible = tracks.flatMap(i => source.tracks[i].staves)
  const guides = new Set(profile === 'score-tab' ? visible.filter(needsGuide) : [])
  if (!project && !expandRests && !guides.size && visible.every(staff => showsStaff(staff, profile)))
    return { score: source, guided: false }

  // A filtered-out staff needs a fallback. Keep all GP indices intact and
  // apply both the fallback and any editing guides to a single display copy.
  const converter = engine.model.JsonConverter
  const score = converter.jsObjectToScore(converter.scoreToJsObject(source), new engine.Settings())
  project?.(score, engine)
  if (expandRests) {
    score.stylesheet.multiTrackMultiBarRest = false
    score.stylesheet.perTrackMultiBarRest = new Set()
  }
  for (const i of tracks) for (const [index, staff] of score.tracks[i].staves.entries()) {
    const original = source.tracks[i].staves[index]
    if (profile === 'score-tab' && showsStaff(original, profile)) {
      if (guides.has(original)) staff.showStandardNotation = true
      continue
    }
    staff.showTablature = profile === 'tab' && showsTab(original, profile)
    staff.showStandardNotation = !staff.showTablature
    staff.showNumbered = staff.showSlash = false
  }
  return { score, guided: guides.size > 0 }
}

export function screenView(engine, current, index, profile, options, cache = {}) {
  const tracks = screenTracks(identities(current.tree), index, options)
  const horizontal = options.flow === 'row'
  // Zoom, layout and theme redraws can reuse this window's last projection.
  // A fresh score (also after undo), filter or part selection replaces it.
  const source = current.score
  // Horizontal layout advances one column per written measure even after
  // drawing a grouped rest. Give it and explicit row counts one bar per column.
  const grouped = groupsEnabled(source, tracks)
  const expandRests = grouped && (options.expandRests || horizontal || options.layout !== 'auto' ||
    hasRestCues(tracks.map(i => source.tracks[i]), 0, source.masterBars.length))
  const concert = options.concert === true
  if (cache.source !== source || cache.profile !== profile || cache.expandRests !== expandRests || cache.concert !== concert ||
      cache.tracks.length !== tracks.length ||
      tracks.some((track, i) => track !== cache.tracks[i])) {
    const project = concert ? concertPlan(current, tracks) : null
    const display = displayNotation(engine, source, tracks, profile, expandRests, project)
    Object.assign(cache, { source, profile, tracks, expandRests, concert, ...display })
  }
  const { score, guided } = cache
  return {
    tracks, score, guided, follow: options.follow, cursor: options.cursor, groupedRests: grouped && !expandRests,
    configure(settings) {
      const display = settings.display
      if (score !== source) display.staveProfile = engine.StaveProfile.Default
      display.scale *= options.zoom / 100
      display.layoutMode = horizontal ? engine.LayoutMode.Horizontal : engine.LayoutMode.Page
      if (options.layout === 'source') display.systemsLayoutMode = engine.SystemsLayoutMode.UseModelLayout
      else if (!horizontal && options.layout !== 'auto') display.barsPerRow = Number(options.layout)
      settings.notation.elements.set(engine.NotationElement.BarNumber, options.numbers)
      settings.notation.rhythmMode = engine.TabRhythmMode[options.tabRhythm]
    },
  }
}

export function scoreScreen(ui, dialog, { engine, current, position, redraw, playbackView, fail, commit, reading, apply, applyStyle }) {
  let state = defaults(), controls = new WeakMap()
  const design = scoreDesign({ current, commit, apply, fail })
  let stylesheet
  const notation = {}
  const file = ui.profile.querySelector('[value="score-tab"]')
  const fileLabel = file.textContent, profileHint = ui.profile.title
  const zoom = ui.zoom
  zoom.replaceChildren(...zooms.map(value => option(value, value + '%')))
  function update(patch, move) {
    const before = state
    try {
      if (!commit()) return
      if (!move && Object.keys(patch).every(key => patch[key] === state[key])) return
      state = { ...state, ...patch }
      if (state.layout !== 'source' || state.flow !== 'page') state.design = false
      // Playback overlays have no effect on the notation or hit boxes.
      if (playbackView && !move && Object.keys(patch).every(key => key === 'cursor' || key === 'follow'))
        playbackView(state)
      else redraw(move)
    } catch (error) {
      state = before
      controls = new WeakMap()
      fail(error)
      redraw()
    } finally { zoom.value = String(state.zoom) }
  }
  const zoomBy = delta => {
    const next = zooms[zooms.indexOf(state.zoom) + delta]
    if (next) update({ zoom: next })
  }
  function exitDesign() {
    if (!state.design) return false
    update({ design: false })
    return true
  }
  ui.finishDesign.onclick = exitDesign
  zoom.onchange = () => update({ zoom: Number(zoom.value) })
  zoom.value = String(state.zoom)
  function focus(on) {
    dialog.classList.toggle('is-reading', on)
    reading(on)
    ui.focus.setAttribute('aria-pressed', String(on))
    ui.focus.textContent = on ? '도구 표시' : '악보만'
    ui.paper.focus({ preventScroll: true })
  }
  ui.focus.onclick = () => {
    if (commit()) focus(!dialog.classList.contains('is-reading'))
  }
  function exitFocus() {
    if (!dialog.classList.contains('is-reading')) return false
    focus(false)
    return true
  }
  function handle(event) {
    if (!event.ctrlKey && !event.metaKey || event.altKey || !['+', '=', '-', '0'].includes(event.key)) return false
    event.preventDefault()
    if (event.key === '0') update({ zoom: 100 })
    else zoomBy(event.key === '-' ? -1 : 1)
    return true
  }
  function tracks(index = position().track) {
    return screenTracks(identities(current().tree), index, state)
  }
  function plan(pos, profile) {
    const snapshot = current()
    if (state.parts === 'picked') {
      const ids = identities(snapshot.tree)
      state.chosen = new Set(screenTracks(ids, pos.track, state).map(i => ids[i]))
    }
    let view
    try {
      view = screenView(engine, snapshot, pos.track, profile, state, notation)
    } catch (error) {
      // A newly selected part may lack a concert key. Restore its
      // unmodified written view and report the exact offending measure.
      if (!(error instanceof ConcertKeyError)) throw error
      state = { ...state, concert: false }
      view = screenView(engine, snapshot, pos.track, profile, state, notation)
      fail(new Error(error.message + ' 악기별 기보로 돌아왔습니다.', { cause: error }))
    }
    ui.written.hidden = !state.concert
    ui.finishDesign.hidden = !state.design
    if (state.design) view.decorate = design.overlay(view.tracks)
    else design.stop()
    const label = view.guided ? fileLabel + ' · 편집용 오선보' : fileLabel
    if (file.textContent !== label) file.textContent = label
    ui.profile.title = view.guided
      ? '화음과 다른 성부를 선택할 수 있게 화면에만 오선보를 덧붙였습니다.'
      : profileHint
    return view
  }

  ui.written.onclick = () => update({ concert: false })

  function draw(host) {
    const snapshot = current(), pos = position()
    const mounted = controls.get(host.firstElementChild)
    if (mounted?.snapshot === snapshot && mounted.state === state && mounted.track === pos.track &&
        (!state.design || mounted.bar === pos.bar)) return
    const { score, tree } = snapshot, shown = new Set(tracks())
    const scroll = host.scrollTop
    const prior = host.contains(document.activeElement) && document.activeElement.dataset.view
    host.innerHTML = `
      <fieldset>
        <legend>악보 보기</legend>
        <button data-view="design" aria-pressed="false">마디 폭과 단 편집</button>
        <label>콘서트 톤 · 실음으로 보기<input data-view="concert" type="checkbox"></label>
        <label>배치<select data-view="flow"><option value="page">여러 단으로 보기</option><option value="row">가로 한 줄</option></select></label>
        <label>한 단의 마디 수<select data-view="layout"></select></label>
        <label>TAB 리듬<select data-view="tabRhythm">
          <option value="Automatic">악보에 맞춤</option><option value="Hidden">숨김</option>
          <option value="ShowWithBars">빔으로 묶기</option><option value="ShowWithBeams">하나씩 표시</option>
        </select></label>
        <label>마디 번호 허용<input data-view="numbers" type="checkbox"></label>
        <label>재생 표시<select data-view="cursor">
          <option value="smooth">부드럽게 이동</option><option value="beat">박마다 이동</option>
          <option value="bar">마디만</option><option value="none">숨김</option>
        </select></label>
        <label>재생 위치 따라가기<input data-view="follow" type="checkbox"></label>
        <button data-view="out" aria-label="악보 축소">−</button>
        <button data-view="actual">100%</button>
        <button data-view="in" aria-label="악보 확대">＋</button>
        <button data-view="reset">보기 초기화</button>
      </fieldset>
      <fieldset data-design="panel" hidden></fieldset>
      <fieldset>
        <legend>여러 마디 쉼표</legend>
        <label>현재 파트보에 저장<input data-view="partRests" type="checkbox"></label>
        <label>총보에 저장<input data-view="ensembleRests" type="checkbox"></label>
        <label>이 창에서만 펼치기<input data-view="expandRests" type="checkbox"></label>
        <p data-view="restHint"></p>
      </fieldset>
      <fieldset>
        <legend>화면에 보일 트랙</legend>
        <button data-view="active">현재 트랙</button><button data-view="all">총보</button>
        <div class="ms-gp-visible-tracks"></div>
        <p>표시할 트랙을 고릅니다. 소리는 믹서에서 바꿉니다.</p>
      </fieldset>`
    const el = key => host.querySelector('[data-view="' + key + '"]')
    el('design').setAttribute('aria-pressed', String(state.design))
    el('design').textContent = state.design ? '조판 마치기' : '마디 폭과 단 편집'
    el('design').onclick = () => update({ design: !state.design, flow: 'page', layout: 'source' })
    if (state.design) {
      const panel = host.querySelector('[data-design="panel"]')
      panel.hidden = false
      design.panel(panel, [...shown], pos.bar)
      panel.querySelector('legend').after(el('design'))
      host.prepend(panel)
    }
    el('layout').replaceChildren(...barsPerLine.map(n =>
      option(n, n === 'auto' ? '폭에 맞춤' : n === 'source' ? '파일에 지정한 배치' : n + '마디')))
    el('layout').disabled = state.flow === 'row'
    for (const key of ['flow', 'layout', 'tabRhythm', 'cursor']) {
      el(key).value = state[key]
      el(key).onchange = event => update({ [key]: event.target.value })
    }
    for (const key of ['numbers', 'follow', 'concert', 'expandRests']) {
      el(key).checked = state[key]
      el(key).onchange = event => update({ [key]: event.target.checked })
    }
    for (const [key, target] of [['partRests', pos.track], ['ensembleRests', 'ensemble']]) {
      const box = el(key)
      const saved = groupedRests(score, target)
      box.checked = saved
      box.disabled = target === 'ensemble' && score.tracks.length === 1
      box.onchange = () => {
        if (!commit() || !applyStyle(setGroupedRests(target, box.checked))) box.checked = saved
      }
    }
    const mode = shown.size === 1 ? '현재 파트보' : '총보'
    const grouped = groupsEnabled(score, [...shown])
    const automatic = state.flow === 'page' && state.layout === 'auto'
    el('expandRests').disabled = !grouped || !automatic
    el('restHint').textContent = mode + ' 기준입니다. ' + (!grouped
      ? '연속된 쉼표를 마디별로 표시합니다.'
      : !automatic
        ? '마디별로 펼칩니다. 여러 단으로 보기에서 폭에 맞춤을 고르면 다시 묶을 수 있습니다.'
        : '반복 기호나 지시가 적힌 쉼표가 있으면 이 보기에서는 모두 펼칩니다.')
    el('in').onclick = () => zoomBy(1)
    el('out').onclick = () => zoomBy(-1)
    el('in').disabled = state.zoom === zooms.at(-1)
    el('out').disabled = state.zoom === zooms[0]
    el('actual').onclick = () => update({ zoom: 100 })
    el('reset').onclick = () => update(defaults())
    for (const parts of ['active', 'all']) {
      el(parts).setAttribute('aria-pressed', String(parts === state.parts))
      el(parts).onclick = () => update({ parts })
    }
    const rows = host.querySelector('.ms-gp-visible-tracks')
    for (const [i, track] of score.tracks.entries()) {
      const box = document.createElement('input'), label = document.createElement('label')
      box.type = 'checkbox'
      box.dataset.view = 'track-' + i
      box.checked = shown.has(i)
      box.disabled = box.checked && shown.size === 1
      label.append((i + 1) + ' · ' + track.name, box)
      rows.append(label)
      box.onchange = () => {
        const ids = identities(tree)
        const keep = ids.filter((_, index) => i === index ? box.checked : shown.has(index))
        const move = keep.includes(ids[pos.track]) ? {} : {
          track: ids.indexOf(keep[0]), staff: 0, voice: 0, beat: 0, note: 0,
        }
        update({ parts: 'picked', chosen: new Set(keep) }, move)
      }
    }
    stylesheet ??= stylesheetPanel({ current, commit, applyStyle })
    host.append(stylesheet.draw())
    if (prior) el(prior)?.focus({ preventScroll: true })
    host.scrollTop = scroll
    controls.set(host.firstElementChild, { snapshot, state, track: pos.track, bar: pos.bar })
  }
  return {
    draw, handle, exitFocus, exitDesign, tracks, plan,
    pending: () => stylesheet?.pending() ?? false,
    destroy() { stylesheet?.destroy() },
    get concert() { return state.concert },
    get follow() { return state.follow },
  }
}
