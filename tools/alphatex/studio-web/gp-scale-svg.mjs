import { checkedDiagram, pointId } from './gp-scale-data.mjs'

const ns = 'http://www.w3.org/2000/svg'
const spacing = 37, inset = 29, head = 51
const shape = {
  dot: ['circle', { r: 14 }], square: ['rect', { x: -14, y: -14, width: 28, height: 28, rx: 3 }],
  diamond: ['path', { d: 'M 0 -17 L 17 0 0 17 -17 0 Z' }],
  triangle: ['path', { d: 'M 0 -17 L 17 14 -17 14 Z' }],
}

function element(parent, name, attrs, text) {
  const node = document.createElementNS(ns, name)
  for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, String(value))
  if (text !== undefined) node.textContent = text
  parent.append(node)
  return node
}

export function scaleSize({ strings, frets, vertical }) {
  const width = Math.max(152, inset * 2 + spacing * (vertical ? strings : frets))
  const height = head + inset + spacing * (vertical ? frets : strings)
  return { width, height }
}

// Keep the text upright in either orientation. The highest string is
// at the top of a horizontal neck and at the right of a vertical neck.
export function scalePicture(input, editor) {
  const diagram = checkedDiagram(input)
  const { name, first, frets, strings, vertical, markers } = diagram
  const svg = document.createElementNS(ns, 'svg')
  const { width, height } = scaleSize(diagram)
  svg.setAttribute('viewBox', [0, 0, width, height].join(' '))
  svg.setAttribute('width', String(width))
  svg.setAttribute('height', String(height))
  svg.setAttribute('role', editor ? 'group' : 'img')
  svg.setAttribute('aria-label', name)
  svg.setAttribute('fill', 'currentColor')
  svg.setAttribute('font-family', 'system-ui, sans-serif')
  svg.setAttribute('font-size', '12')
  element(svg, 'title', {}, name)
  const title = element(svg, 'text', { x: 10, y: 18, 'font-weight': 600, 'font-size': 14 }, name)
  if ([...name].length * 13 > width - 20) {
    title.setAttribute('textLength', String(width - 20))
    title.setAttribute('lengthAdjust', 'spacingAndGlyphs')
  }
  const locate = (string, fret) => vertical
    ? { x: inset + spacing * (strings - string + 0.5), y: head + spacing * (fret - first + 0.5) }
    : { x: inset + spacing * (fret - first + 0.5), y: head + spacing * (string - 0.5) }
  function label({ x, y }, text) {
    element(svg, 'text', { x, y: y + 4, 'text-anchor': 'middle' }, text)
  }
  function line(a, b, thickness, opacity) {
    element(svg, 'line', { x1: a.x, y1: a.y, x2: b.x, y2: b.y,
      stroke: 'currentColor', 'stroke-width': thickness, opacity })
  }
  for (let string = 1; string <= strings; string++) {
    line(locate(string, first - 0.5), locate(string, first + frets - 0.5), 0.8 + string / strings, 0.68)
    label(locate(string, first - 0.9), string)
  }
  for (let i = 0; i <= frets; i++) {
    const fret = first + i
    line(locate(0.65, fret - 0.5), locate(strings + 0.35, fret - 0.5), fret === 1 ? 3.25 : 1, 0.54)
    if (i === frets) break
    label(locate(vertical ? strings + 0.9 : 0.1, fret), fret)
    if (markers && fret > 0 && [0, 3, 5, 7, 9].includes(fret % 12)) {
      const mid = (strings + 1) / 2
      const dots = fret % 12 === 0 && strings > 1 ? [mid - 0.45, mid + 0.45] : [mid]
      for (const position of dots) element(svg, 'circle', { ...locate(position, fret), r: 4, opacity: 0.3 })
    }
  }
  const points = new Map(diagram.points.map(p => [pointId(p), p]))
  const groups = new Map()
  for (let string = 1; string <= strings; string++) for (let fret = first; fret < first + frets; fret++) {
    const place = { string, fret }, id = pointId(place), { x, y } = locate(string, fret)
    const point = points.get(id)
    if (!point && !editor) continue
    const group = element(svg, 'g', { transform: 'translate(' + x + ' ' + y + ')' })
    if (point) {
      const [tag, attrs] = shape[point.symbol]
      element(group, tag, { ...attrs, fill: point.fill, stroke: 'currentColor', 'stroke-width': 0.75 })
      const size = [...point.text].length > 2 ? 9 : 11
      element(group, 'text', { 'text-anchor': 'middle', 'font-size': size, 'font-weight': '600',
        fill: point.ink, y: point.symbol === 'triangle' ? 8 : 4 }, point.text)
    }
    if (!editor) continue
    groups.set(id, group)
    const active = editor.active ? editor.active === id : groups.size === 1
    const hint = string + '번 줄 ' + fret + '프렛 · ' + editor.name(place)
    group.setAttribute('role', 'button')
    group.setAttribute('aria-label', hint + (point ? ' · ' + point.text : ''))
    group.setAttribute('aria-pressed', String(!!point))
    group.setAttribute('tabindex', active ? '0' : '-1')
    group.dataset.point = id
    if (id === editor.active) group.setAttribute('aria-current', 'true')
    element(group, 'title', {}, hint)
    element(group, 'rect', { x: -17, y: -17, width: 34, height: 34, rx: 3, fill: 'transparent' })
    group.addEventListener('click', e => editor.pick(place, e.detail > 1))
    group.addEventListener('keydown', e => {
      const remove = e.key === 'Delete' || e.key === 'Backspace'
      if (remove || e.key === 'Enter' || e.key === ' ') {
        e.preventDefault()
        editor.pick(place, remove, true)
        return
      }
      const dx = Number(e.key === 'ArrowRight') - Number(e.key === 'ArrowLeft')
      const dy = Number(e.key === 'ArrowDown') - Number(e.key === 'ArrowUp')
      if (!dx && !dy) return
      e.preventDefault()
      const next = pointId({ string: string + (vertical ? -dx : dy), fret: fret + (vertical ? dy : dx) })
      if (groups.has(next)) {
        group.setAttribute('tabindex', '-1')
        groups.get(next).setAttribute('tabindex', '0')
        groups.get(next).focus()
      }
    })
  }
  return svg
}

export function scaleFile(diagram) {
  const svg = scalePicture(diagram)
  svg.setAttribute('color', '#1a2330')
  const paper = document.createElementNS(ns, 'rect')
  paper.setAttribute('width', '100%')
  paper.setAttribute('height', '100%')
  paper.setAttribute('fill', '#ffffff')
  svg.prepend(paper)
  return new Blob([new XMLSerializer().serializeToString(svg)], { type: 'image/svg+xml;charset=utf-8' })
}
