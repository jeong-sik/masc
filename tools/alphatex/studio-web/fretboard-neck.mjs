import { fretsOf, hearingAt } from './harmony.mjs'
import { pitchName } from './piano-roll.mjs'
import { writeLabel } from './studio-labels.mjs'

export const kindLabel = { chord: '코드톤', scale: '음계음', tension: '어보이드 후보', other: '다른 음' }

function caption(text) {
  const node = document.createElement('span')
  node.textContent = String(text)
  return node
}

// A fretboard, or a keyboard in one row, whose places can be played. `labels`
// says what each kind of note is.
export function neck(board, play, labels = kindLabel) {
  let shape, cells, focused, sounding
  function build(instrument) {
    const { tuning, frets, capo, chromatic } = instrument
    const last = frets - capo
    board.setAttribute('aria-label', chromatic ? '반음계 건반' : '기타 지판')
    board.classList.toggle('ms-chromatic', !!chromatic)
    board.style.setProperty('--ms-fret-count', last + 1)
    const captions = [caption(chromatic ? 'MIDI' : '줄')]
    for (let fret = 0; fret <= last; fret++) {
      const label = caption(chromatic ? tuning[0] + fret : fret)
      label.className = 'ms-fret-number'
      if (!chromatic && fret && [0, 3, 5, 7, 9].includes((fret + capo) % 12)) label.classList.add('ms-fret-marker')
      captions.push(label)
    }
    for (const [index, pitch] of tuning.entries()) {
      const label = caption(chromatic ? '음이름' : (index + 1) + ' · ' + pitchName(pitch + capo))
      label.className = 'ms-string-label'
      label.style.gridRow = index + 2
      captions.push(label)
    }
    const rows = []
    focused = undefined
    cells = fretsOf(instrument).map(({ pitch, string, fret }) => {
      const button = document.createElement('button')
      button.type = 'button'
      Object.assign(button.dataset, { pitch, string, fret })
      Object.assign(button.style, { gridRow: string + 1, gridColumn: fret + 2 })
      if (chromatic) button.dataset.black = String([1, 3, 6, 8, 10].includes(pitch % 12))
      button.onclick = () => play(pitch, chromatic ? undefined : string)
      button.tabIndex = focused ? -1 : 0
      focused ??= button
      button.onfocus = () => {
        focused.tabIndex = -1
        focused = button
        focused.tabIndex = 0
      }
      const row = rows[string] ??= []
      row[fret] = button
      button.onkeydown = event => {
        const move = { ArrowUp: [-1, 0], ArrowDown: [1, 0], ArrowLeft: [0, -1], ArrowRight: [0, 1] }[event.key]
        if (!move) return
        event.preventDefault()
        rows[string + move[0]]?.[fret + move[1]]?.focus()
      }
      const dot = caption('')
      button.append(dot)
      const location = chromatic ? 'MIDI ' + pitch : string + '번 줄 ' + fret + '프렛'
      return { pitch, string, button, dot, location: location + ' ' + pitchName(pitch), marked: false }
    })
    sounding = null
    board.replaceChildren(...captions, ...cells.map(cell => cell.button))
  }
  function draw(instrument, harmony, picked, suggested) {
    const key = JSON.stringify([instrument.tuning, instrument.capo, instrument.frets, instrument.chromatic])
    if (key !== shape) {
      build(instrument)
      shape = key
    }
    // A tone's spelling and function repeat at the octave. Selection
    // still follows the exact pitch and, for a suggestion, the string.
    const tones = []
    for (const cell of cells) {
      const { pitch, string, button, dot, location, tone: previous } = cell
      const tone = tones[pitch % 12] ??= hearingAt(harmony, pitch)
      if (!previous || previous.kind !== tone.kind || previous.name !== tone.name || previous.resolves !== tone.resolves) {
        cell.tone = tone
        button.title = location + ' · ' + tone.name + ' · ' + labels[tone.kind] + (tone.resolves ? ' → ' + tone.resolves : '')
        button.setAttribute('aria-label', button.title)
        if (previous?.kind !== tone.kind) button.dataset.tone = tone.kind
        writeLabel(dot, instrument.chromatic ? pitchName(pitch) : tone.name)
      }
      const marked = suggested ? suggested.get(pitch) === string : picked.has(pitch)
      if (cell.marked !== marked) {
        cell.marked = marked
        button.classList.toggle('ms-picked-pitch', marked)
      }
    }
    if (instrument.chromatic) {
      const target = [...picked][0] ?? 60
      const first = cells.find(cell => cell.pitch >= target) ?? cells.at(-1)
      if (first && first.button !== focused && !board.contains(document.activeElement)) {
        focused.tabIndex = -1
        focused = first.button
        focused.tabIndex = 0
        const view = board.parentElement
        view.scrollLeft = Math.max(0, focused.offsetLeft - view.clientWidth / 2)
      }
    }
  }
  const at = step => step && cells?.find(cell => cell.pitch === step.pitch && cell.string === step.string)?.button
  // The place that sounds now, or none.
  function sound(step) {
    const button = at(step) ?? null
    if (button === sounding) return
    sounding?.classList.remove('is-sounding')
    button?.classList.add('is-sounding')
    sounding = button
  }
  function reveal(step) {
    const button = at(step), view = board.parentElement
    if (button) view.scrollLeft = Math.max(0, button.offsetLeft - view.clientWidth / 3)
  }
  return Object.assign(draw, { sound, reveal })
}
