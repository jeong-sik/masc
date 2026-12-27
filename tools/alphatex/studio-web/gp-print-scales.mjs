import { atDiagram } from './gp-scale-data.mjs'
import { scalePicture } from './gp-scale-svg.mjs'

// A GP row may occur in several parts or at several written measures.
// Visit each placement, but don't follow repeats or detached table rows.
function selectedDiagrams(tree, score, { first, last, tracks }) {
  if (!tree?.diagrams) throw new Error('음계도를 읽으려면 편집 중인 GP 악보를 다시 여세요.')
  const items = []
  if (!tree.diagrams.size) return items
  for (let bar = first - 1; bar < last; bar++) for (const track of tracks) {
    const part = score.tracks[track]
    for (const staff of part.staves) {
      const placed = []
      for (const voice of staff.bars[bar].voices) {
        if (voice.isEmpty) continue
        for (const beat of voice.beats) {
          const pos = { track, bar, staff: staff.index, voice: voice.index, beat: beat.index }
          const diagram = atDiagram(tree, score, pos)
          if (!diagram) continue
          const key = [track, bar, pos.staff, pos.voice, pos.beat].join('/')
          const name = (track + 1) + ' · ' + part.name + (part.staves.length > 1 ? ' · ' + (pos.staff + 1) + '보표' : '')
          const label = (bar + 1) + '마디 · ' + (pos.voice + 1) + '성부 · ' + (pos.beat + 1) + '번째 박'
          placed.push({ key, pos, diagram, name, label, tick: beat.playbackStart })
        }
      }
      placed.sort((a, b) => a.tick - b.tick || a.pos.voice - b.pos.voice || a.pos.beat - b.pos.beat)
      for (const item of placed) items.push(item)
    }
  }
  return items
}

export function appendScales(tree, score, options, book) {
  const items = selectedDiagrams(tree, score, options)
  if (!items.length) return
  const { lineWidth, available, left, top, text } = book
  const gap = text.size, heading = gap * 2.5, caption = gap * 3
  if (available <= heading + caption + gap)
    throw new Error('음계도와 설명을 담을 공간이 없습니다. 여백을 줄이거나 용지를 바꾸세요.')
  const pictures = new WeakMap()
  let row = [], used = 0, tallest = 0, y = 0, page
  function finishRow() {
    if (!page || y + tallest > available) {
      page = []
      book.pages.push(page)
      y = heading
    }
    let x = left + (lineWidth - used) / 2
    for (const item of row) {
      page.push({ ...item, x, y: top + text.top + y, caption })
      x += item.width + gap
    }
    y += tallest + gap
    row = []
    used = tallest = 0
  }
  for (const { diagram, ...placement } of items) {
    if (!pictures.has(diagram)) pictures.set(diagram, scalePicture(diagram))
    const picture = pictures.get(diagram)
    const w = Number(picture.getAttribute('width')), h = Number(picture.getAttribute('height'))
    const scale = Math.min(1, lineWidth / w, (available - heading - caption) / h)
    const width = Math.min(lineWidth, Math.max(w * scale, 18 * text.size))
    if (row.length && used + gap + width > lineWidth) finishRow()
    if (row.length) used += gap
    row.push({ ...placement, picture, scale, width, inset: (width - w * scale) / 2 })
    used += width
    tallest = Math.max(tallest, caption + h * scale)
  }
  finishRow()
  book.diagramCount = items.length
}

// Keep the editor's vertical/horizontal fingering and every colored marker.
// Import generated vector nodes into the paper coordinate system so neither
// preview CSS nor a nested SVG viewport can resize the plotted points.
export function drawScales(sheet, book, page, add) {
  sheet.dataset.appendix = 'scales'
  const { size, top, family } = book.text
  function line(parent, label, x, y, width, fontSize, weight) {
    const text = add(parent, 'text', { x, y, 'font-size': fontSize, 'font-weight': weight, 'font-family': family })
    text.textContent = label
    if ([...label].length * fontSize > width) {
      text.setAttribute('textLength', String(width))
      text.setAttribute('lengthAdjust', 'spacingAndGlyphs')
    }
  }
  line(sheet, 'Studio 음계도', book.left, book.top + top + size * 1.5, book.lineWidth, size * 1.35, 600)
  for (const item of page) {
    const { pos, x, y, width, scale, picture } = item
    const box = add(sheet, 'g', {
      transform: 'translate(' + x + ' ' + y + ')',
      'data-scale-bar': pos.bar + 1, 'data-scale-track': pos.track + 1, 'data-scale-staff': pos.staff + 1,
      'data-scale-voice': pos.voice + 1, 'data-scale-beat': pos.beat + 1,
    })
    line(box, item.name, 0, size, width, size, 600)
    line(box, item.label, 0, size * 2.25, width, size, 400)
    const board = add(box, 'g', {
      transform: 'translate(' + item.inset + ' ' + item.caption + ') scale(' + scale + ')',
      fill: 'currentColor', color: '#1a2330', 'font-size': picture.getAttribute('font-size'),
      role: 'img', 'aria-label': picture.getAttribute('aria-label'),
    })
    for (const child of picture.children) board.append(child.cloneNode(true))
  }
}
