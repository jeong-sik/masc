import type { Paint } from '../kit/canvas'
import { activity, disk, font, label, numberOf, portrait, rect } from '../kit/canvas-words'
import { needsQueueSpace } from '../kit/places'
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

/** A board over the station. It is red and larger when many wait. */
function board(p: Paint, waiting: number | null, x: number, y: number, many: boolean) {
  const { c } = p, text = numberOf(waiting), size = many ? 27 : 20
  c.font = digits(size)
  const w = Math.min(60, c.measureText(text).width + 16), h = many ? 32 : 24
  c.fillStyle = many ? '#d92a1c' : ink
  c.beginPath()
  c.roundRect(x, y - h, w, h, 6)
  c.fill()
  label(c, text, rect(x + 5, y - h, w - 10, h), digits, size, many ? '#fff' : yellow, 'center', 'figure')
}

export function stop(p: Paint, station: Station, colour: string) {
  const { c } = p, { box, point: { x, y }, port, stop } = station
  const { keeper, receiver, transfer } = stop, { end } = receiver
  const px = port.x + 12, py = port.y + 12, on = { fill: ink, outline: sheet }
  if (port.flow.on && receiver.delivered === null) {
    disk(c, px, py, 9.5, ink)
    disk(c, px, py, 7.5, port.flow.canChange ? sheet : colour)
    label(c, '?', rect(px - 7, py - 7, 14, 14), digits, 13, port.flow.canChange ? ink : sheet, 'center')
  } else {
    disk(c, px, py, 7, ink)
    disk(c, px, py, 4.5, port.flow.canChange ? sheet : colour)
  }
  const wait = receiver.waiting && receiver.waiting.count ? waitingText(receiver, p.unix) : null
  if (!keeper) {
    disk(c, x, y, 21, ink)
    disk(c, x, y, 17, sheet)
    const sign = transfer !== null ? String(transfer) : end.kind === 'group' ? '그룹' : isGone(end) ? '없음' : '역'
    label(c, sign, rect(x - 15, y - 15, 30, 30), title, 15, ink, 'center')
    label(c, end.title, rect(box.x + 2, y + 33, box.width - 4, 19), normal, 15, on, 'center')
    label(c, numberOf(receiver.delivered) + '건', rect(box.x + 3, y + 52, box.width - 6, 17), digits, 14, on, 'center', 'figure')
    return
  }
  const open = isPresent(keeper) || p.light.near === keeper.name
  if (open) {
    disk(c, x, y, 32, ink)
    disk(c, x, y, 29.5, sheet)
    disk(c, x, y, 27, colour)
    portrait(p, keeper.name, x, y, 24, ink, sheet)
  } else {
    disk(c, x, y, 13, ink)
    disk(c, x, y, 8.5, keeper.activity === 'down' ? '#979a98' : sheet)
    if (keeper.activity === 'unobserved') label(c, '?', rect(x - 8, y - 8, 16, 16), normal, 13, ink, 'center')
  }
  const under = y + (open ? 34 : 20)
  if (keeper.backlog !== 0) board(p, keeper.backlog, x + (open ? 17 : 8), y - (open ? 14 : 8), needsQueueSpace(keeper))
  label(c, keeper.name, rect(box.x + 4, under, box.width - 8, 19), normal, 15, on, 'center', 'name')
  const doing = rect(box.x + 9, under + 19, box.width - 18, 17)
  if (wait) {
    c.fillStyle = ink
    c.beginPath()
    c.roundRect(doing.x - 3, doing.y, doing.width + 6, 18, 9)
    c.fill()
    label(c, wait, doing, normal, 12, sheet, 'center')
  } else if (open) label(c, activity(keeper, p.unix), doing, normal, 13, on, 'center')
}

export function freeStop(p: Paint, r: Box & { readonly keeper: SceneKeeper }, incoming: ReadonlySet<number> | undefined) {
  const { keeper, width, x, y } = r, active = isPresent(keeper)
  const colour = active ? ink : '#505657'
  portrait(p, keeper.name, x + 25, y + 32, 19, colour, sheet)
  const group = incoming ? [...incoming].join('·') + '호선' : activity(keeper, p.unix)
  label(p.c, group, rect(x + 50, y + 5, width - 54, 17), normal, 12, colour)
  label(p.c, keeper.name, rect(x + 50, y + 23, width - 54, 20), title, 13, colour, 'left', 'name')
  if (keeper.backlog !== 0) label(p.c, '대기 ' + numberOf(keeper.backlog), rect(x + 50, y + 44, width - 54, 19), normal, 13, ink, 'left', 'figure')
}
