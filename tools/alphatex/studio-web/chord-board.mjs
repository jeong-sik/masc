import { pitchName } from './piano-roll.mjs'
import { hearingAt } from './harmony.mjs'

const markKey = ({ string, fret }) => string + ':' + fret
const label = text => {
  const item = document.createElement('span')
  item.textContent = text
  return item
}

// The diagram and the horizontal neck use the same string/fret coordinates.
// Only the displayed axes change. Open strings always have their own row.
export function chordBoard(host, toggle) {
  const cells = new Map()
  let focus, horizontal
  function select(button) {
    if (focus) focus.tabIndex = -1
    focus = button
    button.tabIndex = 0
  }
  host.onkeydown = event => {
    const move = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[event.key]
    if (!move || !focus) return
    event.preventDefault()
    const x = Number(focus.style.gridColumnStart), y = Number(focus.style.gridRowStart)
    cells.get((x + move[0]) + ':' + (y + move[1]))?.focus()
  }
  function place(item, string, row) {
    const x = horizontal ? row : string, y = horizontal ? string : row
    item.style.gridColumnStart = String(x + 1)
    item.style.gridRowStart = String(y + 1)
    host.append(item)
    if (item.tagName === 'BUTTON') cells.set((x + 1) + ':' + (y + 1), item)
  }
  return function draw({ instrument, first, span, sideways, labels, notes, groups, tones, scale, root }) {
    const { tuning, capo, frets } = instrument
    const length = Math.min(span, frets - capo + 1 - first)
    const rows = [0, ...Array.from({ length }, (_, i) => first + i)]
    const pressed = new Set(notes.map(markKey))
    const fingers = new Map()
    groups.forEach((g, i) => g.strings.forEach(s => fingers.set(s, i + 1)))
    const restore = host.contains(document.activeElement)
    const cursor = focus?.dataset.location
    host.replaceChildren()
    cells.clear()
    focus = null
    horizontal = sideways
    host.classList.toggle('is-sideways', horizontal)
    host.style.setProperty('--columns', horizontal ? rows.length : tuning.length)
    rows.forEach((fret, row) => place(label(fret || '○'), 0, row + 1))
    const axis = string => horizontal ? string : tuning.length - string + 1
    for (const group of groups) {
      if (group.strings.length < 2) continue
      const row = rows.indexOf(group.fret)
      if (row < 0) continue
      const bar = label('')
      bar.className = 'ms-chord-barre'
      place(bar, Math.min(...group.strings.map(axis)), row + 1)
      bar.style[horizontal ? 'gridRowEnd' : 'gridColumnEnd'] = String(Math.max(...group.strings.map(axis)) + 2)
    }
    tuning.forEach((open, index) => {
      const string = index + 1
      place(label(string + ' · ' + pitchName(open + capo)), axis(string), 0)
      const stopped = notes.some(note => note.string === string)
      rows.forEach((fret, row) => {
        const pitch = open + capo + fret
        const note = { string, fret, pitch }
        const pc = pitch % 12, selected = pressed.has(markKey(note))
        const tone = tones.find(t => t.pc === pc)
        const name = tone?.name ?? hearingAt({ tensions: [] }, pitch).name
        const button = document.createElement('button')
        button.type = 'button'
        button.dataset.location = markKey(note)
        button.setAttribute('aria-pressed', String(selected))
        button.classList.toggle('is-root', pc === root)
        button.classList.toggle('is-outside', scale && !tone)
        const muted = !scale && !fret && !stopped
        const role = string + '번 줄 ' + (fret ? fret + '프렛 ' : '개방현 ') + pitchName(pitch)
        button.title = role
        button.setAttribute('aria-label', role + (muted ? ' · 현재 뮤트' : scale && !tone ? ' · 음계 밖' : ''))
        button.onclick = () => toggle(note)
        button.onfocus = () => select(button)
        button.tabIndex = -1
        if (!focus || button.dataset.location === cursor) select(button)
        const text = labels === 'fret' ? fret : labels === 'finger' && !scale && fret ? fingers.get(string) : name
        button.append(label(selected ? text : muted ? '×' : ''))
        place(button, axis(string), row + 1)
      })
    })
    if (restore) focus?.focus({ preventScroll: true })
  }
}
