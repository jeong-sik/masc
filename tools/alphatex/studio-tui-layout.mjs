import stringWidth from 'string-width'
import { barAt, beatText, meterSegments } from './meter-bars.mjs'
import { bold, accent, muted as mutedInk, green, playheadInk, selection, magenta, attention, cellSegments, fitLine } from './terminal-style.mjs'

export const pitchName = n => ['C','C#','D','D#','E','F','F#','G','G#','A','A#','B'][n % 12] + (Math.floor(n / 12) - 1)
const drumNames = new Map([[35,'Kick'],[36,'Kick'],[37,'Stick'],[38,'Snare'],[39,'Clap'],[40,'Snare'],
  [41,'Tom'],[42,'HH cls'],[43,'Tom'],[44,'HH ped'],[45,'Tom'],[46,'HH opn'],[47,'Tom'],[48,'Tom'],
  [49,'Crash'],[50,'Tom'],[51,'Ride'],[52,'China'],[53,'Bell'],[54,'Tamb'],[55,'Splash'],[56,'Cowbl'],[57,'Crash']])

export function studioViewport(columns, rows) {
  const width = Math.max(1, columns - 1)
  // Keep at least one readable measure and its pitch labels beside the list.
  const sidebar = width >= 64 ? Math.min(28, Math.floor(width / 4)) : 0
  return { columns, rows, sidebar, editor: width - (sidebar ? sidebar + 3 : 0), body: Math.max(1, rows - 5) }
}

export function musicTime(project) {
  const segments = meterSegments(project.meters)
  const shortestBeat = segments.reduce((ticks, meter) => Math.min(ticks, 4 * project.ppq / meter.denominator), Infinity)
  const at = tick => {
    const value = barAt(tick, segments, project.ppq)
    let left = 0, right = project.bars.length
    while (left < right) {
      const mid = Math.floor((left + right) / 2)
      if (project.bars[mid].tick <= tick) left = mid + 1
      else right = mid
    }
    const candidate = project.bars[left - 1]
    const source = candidate && tick < candidate.end ? candidate : undefined
    return { bar: source ? source.index + 1 : value.bar, beat: value.beat }
  }
  return { at, maxCellTicks: Math.max(1, Math.floor(shortestBeat)),
    label(tick) { const value = at(tick); return `${value.bar}:${beatText(value.beat)}` } }
}

export function noteLength(ticks, ppq) {
  let a = ticks, b = 4 * ppq
  while (b) { const remainder = a % b; a = b; b = remainder }
  return `${ticks/a}/${4*ppq/a}`
}

export function trackList(all, track, active, muted, solo, height, inspector) {
  const capacity = inspector && height >= inspector.length + 5 ? height - inspector.length - 1 : height
  const selected = all.indexOf(track)
  const start = Math.min(Math.max(0, all.length - capacity), Math.max(0, selected - Math.floor(capacity / 2)))
  const rows = all.slice(start, start + capacity).map((t, i) => {
    const here = i + start === selected
    return [[here ? '› ' : '  ', here ? [bold, accent] : []],
      [String(start + i + 1).padStart(2) + ' ', [mutedInk]],
      [muted(t) ? 'M' : ' ', muted(t) ? [attention] : []], [solo(t) ? 'S ' : '  ', solo(t) ? [green] : []],
      [t.name, here ? active ? [bold, selection] : [bold, accent] : []]]
  })
  if (capacity !== height) rows.push('', ...inspector)
  return rows
}

export function pianoRows({ track, width, height, pitch, tick, step: gridTicks, time, playhead, follow, loop, loopStart, loopEnd }) {
  const step = Math.min(gridTicks, time.maxCellTicks)
  const gutter = track?.channel === 9 ? 9 : 6
  const count = Math.max(1, width - gutter), span = count * step
  const followAt = follow && playhead !== null ? playhead : tick
  const first = Math.floor(followAt / span) * span
  const ruler = Array(count).fill(' '), beat = Array(count).fill(false), measure = Array(count).fill(false)
  let nextLabel = 0
  let previous = first > 0 ? time.at(first - 1) : null
  for (let x = 0; x < count; x++) {
    // A column owns every tick in its span. A dotted step can cross a bar
    // or beat inside that span without ever landing on the boundary.
    const pos = time.at(first + (x + 1) * step - 1)
    measure[x] = previous === null || pos.bar !== previous.bar || pos.beat <= previous.beat
    beat[x] = measure[x] || Math.floor(pos.beat) !== Math.floor(previous.beat)
    previous = pos
    if (x >= nextLabel && (measure[x] || (!x && beat[x]))) {
      const label = measure[x] ? String(pos.bar) : `${pos.bar}.${Math.floor(pos.beat)}`
      for (let i = 0; i < label.length && x + i < count; i++) ruler[x + i] = label[i]
      nextLabel = x + label.length + 1
    }
  }
  const result = [[['Bar'.padEnd(gutter), [mutedInk]], [ruler.join(''), [bold, accent]]]]
  const col = at => Math.floor((at - first) / step)
  const play = playhead !== null ? col(playhead) : -1, cursor = col(tick)
  const marks = beat.map((onBeat, i) => {
    const at = first + i * step, inside = loop && at >= loopStart && at < loopEnd
    return [i === play ? '▼' : i === cursor ? '◆' : inside && (i === col(loopStart) || i === col(loopEnd - 1)) ? '┃'
      : inside ? '━' : measure[i] ? '╋' : onBeat ? '┬' : '─', i === play ? [bold, playheadInk] : i === cursor ? [bold, selection] : inside ? [attention] : [mutedInk]]
  })
  result.push([[' '.repeat(gutter), []], ...cellSegments(marks)])
  const lanes = Math.max(1, Math.min(128, height - result.length))
  const top = Math.max(lanes - 1, Math.min(127, pitch + Math.floor(lanes / 2)))
  const visible = (track?.notes ?? []).filter(n => n.tick < first + span && n.tick + n.duration > first)
  for (let row = 0; row < lanes; row++) {
    const key = top - row
    const cells = beat.map((onBeat, x) => [measure[x] ? '│' : onBeat ? '┆' : key % 12 === 0 ? '·' : ' ', [mutedInk]])
    for (const n of visible) if (n.pitch === key) {
      const from = Math.max(0, col(n.tick)), end = Math.min(count, Math.ceil((n.tick + n.duration - first) / step))
      const selected = n.pitch === pitch && n.tick <= tick && tick < n.tick + n.duration
      for (let x = from; x < end; x++) cells[x] = [x === col(n.tick) ? '■' : '━', selected ? [bold, selection] : [accent]]
    }
    if (play >= 0 && play < count) cells[play] = [cells[play][0] === '■' ? '■' : '│', [playheadInk]]
    if (key === pitch && cursor >= 0 && cursor < count) cells[cursor] = ['◆', [bold, selection]]
    const label = track?.channel === 9 ? drumNames.get(key) ?? String(key) : pitchName(key)
    result.push([[label.padStart(gutter - 2) + '  ', key === pitch ? [bold, magenta] : key % 12 === 0 ? [bold] : [mutedInk]], ...cellSegments(cells)])
  }
  return result
}

export function studioFrame(view, { title, transport, trackHeader, editorHeader, tracks, editor, status, footer, trackFocus }) {
  const fit = line => fitLine(line, view.columns)
  const frame = [fit(title), fit(transport)]
  function panes(left, right) {
    if (!view.sidebar) return fit(right)
    const rail = fitLine(left, view.sidebar + 1)
    return rail + ' '.repeat(Math.max(0, view.sidebar - stringWidth(rail))) + fitLine([[' │ ', [mutedInk]]], 4) + fitLine(right, view.editor + 1)
  }
  const listOnly = trackFocus && !view.sidebar
  frame.push(listOnly ? fit(trackHeader) : panes(trackHeader, editorHeader))
  for (let row = 0; row < view.body; row++) {
    frame.push(listOnly ? fit(tracks[row] ?? '') : panes(tracks[row] ?? '', editor[row] ?? ''))
  }
  frame[Math.max(0, view.rows - 2)] = fit(status)
  frame[view.rows - 1] = fit(footer)
  return frame
}
