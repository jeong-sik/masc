import { byTime } from '../score-mix.mjs'
import { valueAt } from './gp-automation.mjs'

const width = 840, height = 160, inset = 16
const inner = width - inset * 2
const span = height - inset * 2
const full = 1, lastStep = 999, steps = 1000
const clamp = (value, low, high) => Math.max(low, Math.min(high, value))
const svg = (tag, attrs = {}) => {
  const node = document.createElementNS('http://www.w3.org/2000/svg', tag)
  for (const [name, value] of Object.entries(attrs)) node.setAttribute(name, String(value))
  return node
}

export function automationGraph(graph, lane, { first, last }, { pick, drag, commit, cancel }) {
  const { bars, points, min, max } = lane
  const start = bars[first].tick, end = bars[last].end, length = end - start
  const x = ({ bar, position }) =>
    inset + inner * (bars[bar].tick + position * (bars[bar].end - bars[bar].tick) - start) / length
  const y = value => height - inset - span * (value - min) / (max - min)
  const visible = p => p.bar >= first && p.bar <= last
  graph.setAttribute('viewBox', '0 0 ' + width + ' ' + height)
  graph.setAttribute('preserveAspectRatio', 'none')
  const cursor = svg('g', { class: 'ms-mix-point', 'pointer-events': 'none' })
  cursor.append(svg('line', { y1: 0, y2: height }), svg('circle', { r: 8 }))
  const ticks = svg('g', { class: 'ms-mix-grid' })
  const stride = Math.max(1, Math.ceil((last + 1 - first) / 12))
  for (let bar = first; bar <= last; bar += stride) {
    const at = x({ bar, position: 0 })
    const label = svg('text', { x: at + 4, y: 12 })
    label.textContent = String(bar + 1)
    ticks.append(svg('line', { x1: at, x2: at, y1: 0, y2: height }), label)
  }
  for (const value of [min, (min + max) / 2, max])
    ticks.append(svg('line', { x1: inset, x2: width - inset, y1: y(value), y2: y(value) }))

  let moving
  const background = svg('path', { class: 'ms-mix-path', fill: 'none' })
  const dots = svg('g', { class: 'ms-mix-dots' })
  const left = { bar: first, position: 0 }, right = { bar: last, position: full }
  function paint(list) {
    const firstActive = list.findLast(p => byTime(p, left) <= 0)
    let d = 'M' + inset + ' ' + y(valueAt({ ...lane, points: list }, left))
    let progressive = firstActive?.linear
    for (const point of list) if (visible(point)) {
      const at = x(point), level = y(point.value)
      d += progressive ? 'L' + at + ' ' + level : 'H' + at + 'V' + level
      progressive = point.linear
    }
    const level = y(valueAt({ ...lane, points: list }, right))
    d += progressive ? 'L' + (width - inset) + ' ' + level : 'H' + (width - inset)
    background.setAttribute('d', d)
  }
  function highlight(point, selected) {
    cursor.style.display = point && visible(point) ? '' : 'none'
    if (point && visible(point)) {
      cursor.setAttribute('transform', 'translate(' + x(point) + ' 0)')
      cursor.querySelector('circle').setAttribute('cy', String(y(point.value)))
    }
    for (const node of dots.children) node.classList.toggle('is-moving', moving?.original === points[node.dataset.mixPoint])
    paint(point && visible(point) ? [...points.filter(p => p !== selected), point].sort(byTime) : points)
  }
  graph.replaceChildren(ticks, background, dots, cursor)
  for (const [index, p] of points.entries()) if (visible(p)) {
    const node = svg('circle', { cx: x(p), cy: y(p.value), r: 7, 'data-mix-point': index })
    const title = svg('title')
    title.textContent = (p.bar + 1) + '마디 · ' + (p.position * 100).toFixed(1) + '% · ' + lane.describe(p.value)
    node.append(title)
    dots.append(node)
  }
  function fromPointer(event) {
    const box = graph.getBoundingClientRect()
    const time = clamp(((event.clientX - box.left) / box.width * width - inset) / inner, 0, full)
    const coordinate = start + time * length
    const bar = bars.find(b => b.index >= first && b.index <= last && coordinate < b.end) ?? bars[last]
    const position = clamp(Math.round((coordinate - bar.tick) * steps / (bar.end - bar.tick)), 0, lastStep) / steps
    const level = 1 - ((event.clientY - box.top) / box.height * height - inset) / span
    return { bar: Math.min(last, bar.index), position, value: clamp(Math.round(min + level * (max - min)), min, max) }
  }
  graph.onpointerdown = e => {
    if (e.button !== 0 || !e.isPrimary || moving) return
    e.preventDefault()
    graph.focus({ preventScroll: true })
    const original = points[e.target.dataset.mixPoint]
    moving = { id: e.pointerId, original, changed: false }
    graph.setPointerCapture(e.pointerId)
    if (original) pick(original)
    else drag(fromPointer(e), null)
  }
  graph.onpointermove = e => {
    if (moving?.id !== e.pointerId) return
    moving.changed = true
    drag(fromPointer(e), moving.original ?? null)
  }
  graph.onpointerup = e => {
    if (moving?.id !== e.pointerId) return
    const { changed, original } = moving
    moving = undefined
    if (changed && original) commit()
    else cancel(false)
  }
  graph.onpointercancel = graph.onlostpointercapture = e => {
    if (moving?.id !== e.pointerId) return
    moving = undefined
    cancel(true)
  }
  graph.onkeydown = e => {
    if (e.key === 'Escape' && moving) {
      e.preventDefault()
      const id = moving.id
      moving = undefined
      graph.releasePointerCapture(id)
      cancel(true)
    }
  }
  return highlight
}
