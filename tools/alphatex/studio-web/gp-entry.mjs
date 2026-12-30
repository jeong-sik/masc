import { entryStep, onString, putFret } from './gp-entry-edit.mjs'
import { showsTab } from './gp-screen.mjs'
import { keyName } from './piano-roll.mjs'
import { isInsertKey } from './context-menu.mjs'

const twoDigitWindow = 650
const address = ['track', 'staff', 'bar', 'voice', 'beat', 'note', 'anchor']
const arrows = ['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown']
const erase = ['Delete', 'Backspace', 'removeBeat']
const commands = ['Insert', 'r', '+', '-', '.', ...erase]

function command(event) {
  const key = keyName(event)
  if (isInsertKey(event)) return 'Insert'
  if (event.shiftKey && (key === 'Delete' || key === 'Backspace')) return 'removeBeat'
  if (event.shiftKey && key !== '+' && key !== '_') return null
  if (key === '=') return '+'
  if (key === '_') return '-'
  return key
}

export function writtenEntry({ archive, position, profile = () => 'score-tab', select, apply, report, fail, changed }) {
  let line = null, pending, moving = false

  function cursorAtSelection() {
    const pos = position()
    const staff = pos && pos.selected !== false && archive.current.score.tracks[pos.track]?.staves[pos.staff]
    if (!showsTab(staff, profile())) return { string: null, strings: 0, fret: null }
    const beat = staff.bars[pos.bar]?.voices[pos.voice]?.beats[pos.beat]
    const strings = staff.tuning.length
    const selected = beat?.notes[pos.note]
    const cursor = Number.isInteger(line) && line >= 1 && line <= strings ? line : 1
    let string = selected?.isStringed ? strings + 1 - selected.string : cursor
    // A restored selection can point to an empty line in a chord.
    if (pos.note === -1 && onString(beat, string) !== -1)
      string = staff.tuning.findIndex((_, i) => onString(beat, i + 1) === -1) + 1
    if (string < 1 || string > strings) return { string: null, strings, fret: null }
    const fret = beat?.notes[onString(beat, string)]?.fret ?? null
    return { string, strings, fret }
  }

  function state() {
    const cursor = cursorAtSelection()
    // A hidden TAB may become visible again before the two-digit timer fires.
    if (pending && !current(pending, cursor.string)) take()
    return { ...cursor, digits: pending?.digits ?? '' }
  }

  function take() {
    const previous = pending
    pending = undefined
    if (previous) clearTimeout(previous.timer)
    return previous
  }

  function cancel(reset = true, inputString = null) {
    take()
    // The host also calls cancel when an edit synchronously selects its result.
    if (moving) return
    if (reset) line = inputString
    changed(state())
  }

  function run(string, build) {
    const previous = line
    try {
      const plan = build()
      if (!plan) return true
      moving = true
      line = plan.string ?? string
      if (!plan.change) select(plan.move)
      else if (!apply(plan.change, plan.move)) {
        line = previous
        return false
      }
      return true
    } catch (error) {
      line = previous
      fail(error)
      return false
    } finally {
      moving = false
      changed(state())
    }
  }

  // Only the exact revision, address and string that received the first digit
  // may accept its second digit, explicit confirmation or timeout.
  function current(input, string) {
    const pos = position()
    return pos && input.revision === archive.current && input.profile === profile()
      && address.every(field => pos[field] === input.pos[field]) && input.string === string
  }

  function commit() {
    const input = take()
    if (!input) return true
    if (!current(input, cursorAtSelection().string)) {
      changed(state())
      return false
    }
    return run(input.string, () => {
      const edit = putFret(input.revision, input.pos, input.string, Number(input.digits))
      if (!edit) report('이 줄에 같은 프렛이 있습니다.')
      return edit
    })
  }

  function digit(key, string) {
    if (pending && current(pending, string)) {
      pending.digits += key
      commit()
      return
    }
    take()
    const input = { revision: archive.current, pos: { ...position() }, profile: profile(), string, digits: key }
    input.timer = setTimeout(() => { if (pending === input) commit() }, twoDigitWindow)
    pending = input
    changed(state())
  }

  // Called by the editor only while the score surface owns keyboard focus.
  function handle(event) {
    if (event.defaultPrevented || event.isComposing || !isInsertKey(event) && (event.metaKey || event.ctrlKey) || event.altKey ||
        position()?.selected === false) return false
    const target = event.target
    if (target && (!target.closest?.('[data-gp="paper"]')
        || target.closest('input,textarea,select,button,[contenteditable]'))) return false
    const key = command(event)
    const { string } = state()
    const number = /^[0-9]$/.test(key)
    const arrow = arrows.includes(key)
    if (number || arrow) {
      if (string === null) return false
    } else if (!commands.includes(key) && !(pending && (key === 'Escape' || key === 'Enter'))) return false
    event.preventDefault()
    if (event.repeat && !arrow) return true
    if (number) digit(key, string)
    else if (pending && (key === 'Escape' || erase.includes(key))) cancel(false)
    else if (key === 'Enter') commit()
    else {
      if (key === 'r') take()
      if (commit()) run(string, () => entryStep(archive.current, position(), string, key, event.repeat))
    }
    return true
  }

  return { handle, cancel, commit, state }
}
