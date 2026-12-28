import { isBeatRange } from './gp-beat-selection.mjs'
import { overviewGesture } from './gp-overview-gesture.mjs'
import { overviewGrid } from './gp-overview-grid.mjs'
import { moveTrack } from './gp-track-order.mjs'
import { setTrack, stripSteps, trackFields } from './gp-track.mjs'

const compactWidth = 640
const states = { mute: 'Mute', solo: 'Solo' }
const levels = { volume: '음량', balance: '좌우' }

function element(parent, kind, key, text) {
  const node = parent.ownerDocument.createElement(kind)
  if (key) node.dataset.overview = key
  if (text) node.textContent = text
  parent.append(node)
  return node
}

function button(parent, key, icon, title) {
  const node = element(parent, 'button', key, icon)
  node.type = 'button'
  node.title = title
  node.setAttribute('aria-label', title)
  return node
}

function fields({ score, tree }, track) {
  return trackFields({ part: tree.row('Tracks', tree.order[track]), staff: score.tracks[track].staves[0] })
}

function displayLevel(input) {
  const delta = input.valueAsNumber - stripSteps / 2
  const volume = input.dataset.overview === 'volume'
  const label = volume ? input.value : delta === 0 ? 'C' : (delta < 0 ? 'L' : 'R') + Math.abs(delta)
  input.nextElementSibling.textContent = label
  input.setAttribute('aria-valuetext', volume ? input.value + ' / ' + stripSteps :
    delta === 0 ? '중앙' : (delta < 0 ? '왼쪽 ' : '오른쪽 ') + Math.abs(delta))
}

function strip(doc, current, track) {
  const values = fields(current, track)
  const title = (track + 1) + ' · ' + values.name
  const row = doc.createElement('div')
  row.dataset.overview = 'strip'
  row.dataset.track = track
  row.style.setProperty('--track-tint', values.color)
  row.setAttribute('role', 'rowheader')
  row.setAttribute('aria-label', title)
  button(row, 'name', title, title)
  for (const [key, state] of Object.entries(states)) {
    const toggle = button(row, key, state[0], title + (key === 'mute' ? ' 음소거' : ' 독주'))
    toggle.setAttribute('aria-pressed', values.state === state)
  }
  for (const [key, name] of Object.entries(levels)) {
    const label = element(row, 'label', 'level')
    const input = element(label, 'input', key)
    Object.assign(input, { type: 'range', min: 0, max: stripSteps, value: values[key] })
    input.setAttribute('aria-label', title + ' 시작 ' + name)
    element(label, 'output')
    displayLevel(input)
  }
  return row
}

function voiceAt(score, pos, track, bar) {
  if (track === pos.track) return { staff: pos.staff, voice: pos.voice }
  const staves = score.tracks[track].staves
  const staff = Math.max(0, staves.findIndex(s => !s.bars[bar].isRestOnly))
  const voice = Math.max(0, staves[staff].bars[bar].voices.findIndex(v => !v.isRestOnly))
  return { staff, voice }
}

export function trackOverview(host, { select, clear, apply, mix, openPanel, commit, focus, fail, follow = () => true }) {
  const doc = host.ownerDocument, view = doc.defaultView
  const events = new view.AbortController(), { signal } = events
  const scroll = element(host, 'div', 'scroll')
  const corner = doc.createElement('div')
  corner.dataset.overview = 'corner'
  corner.setAttribute('role', 'columnheader')
  const tools = element(corner, 'div', 'tools')
  button(tools, 'add', '+', '악기 선택과 트랙 추가')
  button(tools, 'mix', '믹서', '믹서 열기')
  const compact = button(tools, 'compact', '‹', '트랙 간단히 보기')
  const up = button(corner, 'up', '↑', '선택한 트랙을 위로')
  const down = button(corner, 'down', '↓', '선택한 트랙을 아래로')
  for (const title of Object.values(levels)) element(corner, 'span', 'level', title)
  let current, pos, preferred
  const grid = overviewGrid(scroll, corner, (snapshot, track) => strip(doc, snapshot, track), signal, follow)
  const ready = () => !!current && !signal.aborted && !host.hidden && !host.inert

  function resize() {
    if (signal.aborted) return
    const small = preferred ?? (scroll.offsetWidth || scroll.clientWidth || view.innerWidth) < compactWidth
    scroll.dataset.compact = small
    compact.setAttribute('aria-pressed', small)
    compact.textContent = small ? '›' : '‹'
    compact.title = small ? '음량과 좌우 펼치기' : '트랙 간단히 보기'
    grid.resize()
  }

  // Committing a pending fret can synchronously reopen the GP and repaint
  // this entire grid. Address the new score only if the part still matches.
  function command(track, action) {
    if (!ready()) return false
    const identity = current.tree.parts.get(current.tree.order[track])
    try {
      if (commit() === false || !ready()) return false
      if (!identity || current.tree.parts.get(current.tree.order[track]) !== identity)
        throw new Error('트랙이 바뀌었습니다. 다시 선택하세요.')
      return action() !== false
    } catch (error) {
      fail(error)
      return false
    }
  }

  const cancel = overviewGesture(scroll, grid, {
    state: () => ({ current, pos }), ready, fail, clear,
    returnToScore: () => command(pos.track, focus),
    choose({ track, bar, anchor }, keyboard) {
      return command(track, () => {
        const place = voiceAt(current.score, pos, track, bar)
        select({ track, bar, anchor, ...place, unit: 'bars', beat: 0, note: 0 })
        if (!keyboard) focus()
      })
    },
  }, signal)

  function changeMix(track, changes) {
    const position = { track, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
    return mix(setTrack(position, changes), {})
  }
  scroll.addEventListener('click', event => {
    const target = event.target.closest('button')
    if (!target || !ready()) return
    const key = target.dataset.overview
    const track = Number(target.closest('[data-track]')?.dataset.track ?? pos.track)
    command(track, () => {
      switch (key) {
        case 'compact':
          preferred = scroll.dataset.compact !== 'true'
          return resize()
        case 'mix': return openPanel('mix')
        case 'add':
          openPanel('track')
          host.closest('.ms-gp-editor')?.querySelector('[data-gp-field=newTrackKind]')?.focus()
          return
        case 'up':
        case 'down': {
          const next = track + (key === 'up' ? -1 : 1)
          return apply(moveTrack(pos, next), { ...pos, track: next })
        }
        case 'mute':
        case 'solo': {
          const state = fields(current, track).state === states[key] ? 'Default' : states[key]
          return changeMix(track, { state })
        }
        case 'name':
          if (track !== pos.track || pos.selected === false) {
            const reset = isBeatRange(pos) ? { unit: 'bars', anchor: pos.bar } : {}
            select({ track, ...voiceAt(current.score, pos, track, pos.bar), ...reset, beat: 0, note: 0 })
          }
          focus()
          return
      }
    })
  }, { signal })

  scroll.addEventListener('input', event => {
    if (Object.hasOwn(levels, event.target.dataset.overview)) displayLevel(event.target)
  }, { signal })
  scroll.addEventListener('change', event => {
    const input = event.target, key = input.dataset.overview
    if (!Object.hasOwn(levels, key)) return
    const track = Number(input.closest('[data-track]').dataset.track), value = input.valueAsNumber
    const restore = fields(current, track)[key]
    if (value === restore) return
    if (!command(track, () => changeMix(track, { [key]: value }))) {
      input.value = String(restore)
      displayLevel(input)
    }
  }, { signal })

  const observer = view.ResizeObserver && new view.ResizeObserver(resize)
  if (observer) observer.observe(scroll)
  else view.addEventListener('resize', resize, { signal })
  resize()
  return {
    viewport: grid.viewport,
    update(snapshot, position, area) {
      if (signal.aborted) return
      if (snapshot !== current || pos !== position) cancel()
      current = snapshot
      pos = position
      const first = pos.selected === false || pos.track === 0
      const last = pos.selected === false || pos.track + 1 === current.score.tracks.length
      if (up.disabled !== first) up.disabled = first
      if (down.disabled !== last) down.disabled = last
      grid.update(current, pos, area)
    },
    play: grid.play,
    destroy() {
      if (signal.aborted) return
      cancel()
      events.abort()
      observer?.disconnect()
      scroll.remove()
      current = pos = undefined
    },
  }
}
