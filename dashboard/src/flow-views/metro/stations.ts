import type { Paint } from '../kit/canvas'
import { activity, disk, font, label, numberOf, portrait, rect } from '../kit/canvas-words'
import { waitingText } from '../waiting'
import type { Box } from '../look'
import { isGone, isPresent, type SceneKeeper } from '../scene'
import type { Station } from './plan'

export const title = font('look-metro-name, sans-serif', 800)
export const normal = font('look-metro-name, sans-serif', 700)
export const digits = font('look-metro-number, look-metro-name, sans-serif', 700)
export const ink = '#151c20', sheet = '#f4f5e9', yellow = '#ffcf22'
export const lines = ['#e4192e', '#2039c3', '#8226c1', '#00835b', '#0076a0', '#627813', '#c81772', '#dc6109',
  '#864121', '#007072', '#6850ad', '#866809', '#96385b', '#285d77', '#9d3224', '#455452']

/** One small passenger per waiting item where they fit. The figure is always the full count. */
function queue(p: Paint, keeper: SceneKeeper, x: number, y: number, w: number, h: number) {
  const { c } = p, n = keeper.backlog
  if (n === 0) return
  const across = Math.max(0, Math.floor((w - 4) / 7)), rows = Math.max(0, Math.floor((h - 24) / 12))
  const people = Math.min(n ?? 0, rows * across)
  label(c, numberOf(n), rect(x, y, w, h - Math.ceil(people / Math.max(1, across)) * 12), digits, 34, ink, 'center', 'figure')
  for (let i = 0; i < people; i++) {
    const px = x + 2 + i % across * 7, py = y + h - 10 - Math.floor(i / across) * 12
    c.fillStyle = ink
    c.fillRect(px, py + 2, 5, 7)
    disk(c, px + 2.5, py, 1.85, '#e8481f')
    c.fillStyle = sheet
    c.fillRect(px + 1, py + 4, 1, 1)
    c.fillRect(px + 3, py + 4, 1, 1)
  }
}

export function stop(p: Paint, station: Station, colour: string, reversed: boolean) {
  const { c } = p, { box, point, port, stop } = station
  const { keeper, receiver, transfer } = stop, { end } = receiver
  const x = point.x, y = point.y
  const socketX = port.x + port.width / 2, socketY = port.y + port.height / 2
  disk(c, socketX, socketY, 8, ink)
  disk(c, socketX, socketY, 5, port.flow.canChange ? sheet : colour)
  const start = box.x + (reversed ? 0 : port.width), w = box.width - port.width
  const below = box.y + box.height - 35
  if (!keeper) {
    disk(c, x, y, 19, ink)
    disk(c, x, y, 15, sheet)
    const sign = transfer !== null ? String(transfer) : end.kind === 'group' ? '그룹' : isGone(end) ? '없음' : '역'
    label(c, sign, rect(x - 14, y - 14, 28, 28), title, 13, ink, 'center')
    label(c, end.title, rect(box.x + 2, below, box.width - 4, 18), normal, 14, ink, 'center')
    label(c, numberOf(receiver.delivered) + '건', rect(box.x + 3, below + 18, box.width - 6, 16), digits, 14, ink, 'center', 'figure')
    return
  }
  const open = isPresent(keeper) || p.light.near === keeper.name
  const crowd = keeper.backlog !== 0
  const radius = Math.min(below - y - 2, crowd ? w * 0.27 : w * 0.38, 42)
  const cx = crowd ? start + (reversed ? w - radius - 2 : radius + 2) : start + w / 2
  if (open) {
    disk(c, cx, y, radius + 2, ink)
    disk(c, cx, y, radius, sheet)
    disk(c, cx, y, radius - 3, colour)
    portrait(p, keeper.name, cx, y, radius - 6, ink, sheet)
  } else {
    disk(c, cx, y, 12, ink)
    disk(c, cx, y, 8, keeper.activity === 'down' ? '#979a98' : sheet)
    if (keeper.activity === 'unobserved') label(c, '?', rect(cx - 8, y - 8, 16, 16), normal, 13, ink, 'center')
  }
  if (crowd) {
    const size = w - 2 * radius - 7, at = reversed ? start : start + w - size
    c.fillStyle = sheet
    c.fillRect(at, y - radius, size, 2 * radius)
    queue(p, keeper, at, y - radius, size, radius * 2)
  }
  c.fillStyle = sheet
  c.fillRect(box.x + 2, below, box.width - 4, 33)
  label(c, keeper.name, rect(box.x + 4, below, box.width - 8, 17), normal, 14, ink, 'center', 'name')
  const wait = receiver.waiting && receiver.waiting.count ? waitingText(receiver, p.unix) : null
  if (wait) {
    c.fillStyle = ink
    c.beginPath()
    c.roundRect(box.x + 6, below + 17, box.width - 12, 17, 9)
    c.fill()
  }
  label(c, wait ?? activity(keeper, p.unix), rect(box.x + 9, below + 17, box.width - 18, 17), normal, 12, wait ? sheet : ink, 'center')
}

export function freeStop(p: Paint, r: Box & { readonly keeper: SceneKeeper }, incoming: ReadonlySet<number> | undefined) {
  const { keeper, width, x, y } = r, active = isPresent(keeper)
  const colour = active ? ink : '#505657'
  portrait(p, keeper.name, x + 23, y + 32, 17, colour, sheet)
  const group = incoming ? [...incoming].join('·') + '호선' : activity(keeper, p.unix)
  label(p.c, group, rect(x + 46, y + 5, width - 50, 17), normal, 12, colour)
  label(p.c, keeper.name, rect(x + 46, y + 23, width - 50, 20), title, 13, colour, 'left', 'name')
  if (keeper.backlog !== 0) label(p.c, '대기 ' + numberOf(keeper.backlog), rect(x + 46, y + 44, width - 50, 19), normal, 13, ink, 'left', 'figure')
}
