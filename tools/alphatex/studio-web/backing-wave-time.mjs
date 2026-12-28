import { waveWidth } from './backing-track-grid.mjs'
import { firstPoint, markerAddress, markerKey, markerLabel } from './backing-markers.mjs'

export const clamp = (value, low, high) => Math.max(low, Math.min(high, value))
const perSecond = 1000
const fine = 1 / perSecond
const coarse = 0.1

// Match the file-time number boxes. A decoded file may end between
// milliseconds, so let a trim handle reach the exact last sample.
export const rounded = time => Math.round(time * perSecond) / perSecond
export const fileTime = (seconds, duration) => seconds >= duration ? duration : clamp(rounded(seconds), 0, duration)

function beside(value, direction) {
  const scaled = value * perSecond
  const step = (direction === 1 ? Math.floor(scaled) + 1 : Math.ceil(scaled) - 1) / perSecond
  return step === value ? rounded(step + direction * fine) : step
}

export function handles({ markers, settings, duration }) {
  const controls = new Map()
  const start = settings?.inSeconds ?? 0, end = settings?.outSeconds ?? duration
  function handle(key, label, seconds, low, high, address) {
    // An imported point may already occupy the only sub-ms gap. Do not
    // move that point just because the user focused or clicked its handle.
    controls.set(key, { key, label, address, seconds, low: Math.min(low, seconds), high: Math.max(high, seconds) })
  }
  handle('in', '반주 시작', start, 0, beside(end, -1))
  handle('out', '반주 끝', end, beside(start, 1), duration)
  for (const [i, point] of markers.entries()) {
    const before = markers[i - 1], after = markers[i + 1]
    const first = firstPoint(point)
    const low = first ? -Infinity : Math.max(0, before ? beside(before.seconds, 1) : 0)
    const high = after ? beside(after.seconds, -1) : first ? beside(duration, -1) : duration
    handle(markerKey(point), markerLabel(point) + ' 동기화점', point.seconds, low, high, markerAddress(point))
  }
  return controls
}

export function adjusted(point, seconds, duration) {
  const next = seconds >= duration ? duration : rounded(seconds)
  return clamp(next, point.low, point.high)
}

export function byKey(event, point, duration) {
  const step = event.shiftKey ? coarse : fine
  switch (event.key) {
    case 'ArrowDown':
    case 'ArrowLeft': return adjusted(point, point.seconds - step, duration)
    case 'ArrowUp':
    case 'ArrowRight': return adjusted(point, point.seconds + step, duration)
    case 'PageDown': return adjusted(point, point.seconds - 1, duration)
    case 'PageUp': return adjusted(point, point.seconds + 1, duration)
    case 'Home': return Math.min(point.high, Number.isFinite(point.low) ? point.low : 0)
    case 'End': return point.high
    default: return null
  }
}

export function windowAt({ duration, clip }, zoom, offset) {
  // At maximum zoom one column represents one input frame or one
  // millisecond, whichever is shorter. Powers of two line up the tiles.
  const detail = duration * Math.max(perSecond, clip.sampleRate) / waveWidth
  const maxZoom = Math.max(1, 2 ** Math.ceil(Math.log2(detail)))
  const span = duration / zoom
  const left = clamp(offset, 0, duration - span)
  const right = left === duration - span ? duration : left + span
  return { duration, zoom, maxZoom, left, span, right }
}

export function inWindow(view, seconds) {
  return Number.isFinite(seconds) && seconds >= view.left && seconds <= view.right
}

export const column = (view, time) => waveWidth * (time - view.left) / view.span
