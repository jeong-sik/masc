import type { Paint } from '../kit/canvas'
import { activity, census, dim, inView, label, numberOf, rect } from '../kit/canvas-words'
import type { SceneKeeper } from '../scene'
import type { Atlas, Officer } from './plan'
import { territory } from './map'
import { banner, bevel, blue, fill, gold, heavy, ink, paper, portraits, provinces, red, regular, shade,
  type Pen, type Portraits } from './tiles'

const elapsed = (k: SceneKeeper, unix: number) => k.activity === 'turning' && k.turnStartedAt !== null
  ? Math.max(0, unix - k.turnStartedAt) : null

function bar(c: Pen, x: number, y: number, size: number, n: number | null, largest: number, colour: string) {
  fill(c, x, y, size, 7, ink)
  if (n === null) {
    for (let a = 0; a < size - 1; a += 4) fill(c, x + a, y + 3, 2, 1, '#82768f')
    return
  }
  const width = Math.min(size - 2, Math.floor((size - 2) * n / largest))
  if (width <= 0) return
  fill(c, x + 1, y + 1, width, 5, colour)
  fill(c, x + 1, y + 1, width, 1, paper)
}

function officer(p: Paint, r: Officer, images: Portraits, waiting: number, running: number) {
  const { x, y, width, height, keeper: k, full } = r, { c, unix } = p
  const side = full ? 48 : 32
  bevel(c, x, y, width, height, blue, '#8d523d')
  images(p, k.name, Math.round(x + (width - side) / 2), y + 7, side)
  label(c, k.name, rect(x + 6, y + side + 10, width - 12, 19), regular, 13, paper, 'center', 'name')
  if (!full) return
  const values = [
    [k.backlog, waiting, '#fb5d51', numberOf(k.backlog)],
    [elapsed(k, unix), running, '#fdbe37', activity(k, unix)],
    [k.contextPct, 100, '#68aeff', k.contextPct === null ? '?' : k.contextPct + '%'],
  ] as const
  const room = width - 69
  for (const [i, [value, most, colour, text]] of values.entries()) {
    const top = y + 76 + i * 14
    bar(c, x + 8, top + 3, room, value, most, colour)
    label(c, text, rect(x + room + 9, top, 53, 14), regular, 12, paper, 'right', 'figure')
  }
}

export function show() {
  const images = portraits(), terrain = provinces()
  return (p: Paint, map: Atlas) => {
    const { c, width, scene, top, height } = p, { area, roll } = map
    c.imageSmoothingEnabled = false
    fill(c, 0, top, width, height, ink)
    bevel(c, 1, 1, width - 2, 39, shade)
    label(c, '촛불지', rect(16, 4, 104, 31), heavy, 27, gold)
    label(c, census(scene), rect(131, 6, 210, 28), regular, 16, paper)
    label(c, scene.flows === null ? '흐름 미확인' : '흐름 ' + scene.flows.length + '개',
      rect(349, 6, 163, 28), regular, 15, paper)
    if (!scene.asks?.length) label(c, scene.asks === null ? '질문 미확인' : '열린 질문이 없습니다',
      rect(526, 6, 230, 28), regular, 15, gold)
    if (scene.diskPct !== null) label(c, '디스크 ' + scene.diskPct + '%', rect(width - 213, 6, 191, 28), regular, 15, paper, 'right')
    terrain(p, 0, area.x, area.y, area.width, area.height)
    for (const province of map.provinces) if (inView(p, province)) {
      terrain(p, province.route.flow.tint, province.x, province.y, province.width, province.height)
      territory(p, province, map.peak)
    }
    if (!map.provinces.length) {
      const box = rect(area.x + 30, area.y + 20, area.width - 60, 57)
      bevel(c, box.x, box.y, box.width, box.height, shade)
      label(c, scene.flows === null ? '흐름 미확인' : '흐름이 없습니다', box, heavy, 21, paper, 'center')
    }
    bevel(c, roll.x, roll.y, roll.width, roll.height, '#1a1738')
    label(c, '대기  ·  턴 시간  ·  컨텍스트', rect(roll.x + 6, roll.y, roll.width - 12, 30), heavy, 15, gold, 'center')
    const waiting = Math.max(1, ...scene.keepers.map(k => k.backlog ?? 0))
    const running = Math.max(1, ...scene.keepers.map(k => elapsed(k, p.unix) ?? 0))
    for (const r of map.officers) if (inView(p, r)) {
      c.save()
      dim(p, r, 0.49)
      officer(p, r, images, waiting, running)
      c.restore()
    }
    for (const r of map.regions) if (r.kind === 'ask' && inView(p, r)) {
      c.save()
      dim(p, r, 0.54)
      bevel(c, r.x, r.y, r.width, r.height, red)
      bevel(c, r.x + 4, r.y + 4, r.width - 8, r.height - 8, blue, shade)
      images(p, r.ask.keeper, r.x + 14, r.y + 14, 64)
      const name = r.ask.keeper + (r.ask.canAnswer ? '' : ' · 읽기 전용')
      label(c, name, rect(r.x + 93, r.y + 11, r.width - 113, 19), regular, 15, banner(5))
      label(c, r.ask.text, rect(r.x + 93, r.y + 32, r.width - 117, 49), heavy, 19, paper, 'left', 'two')
      c.restore()
    }
  }
}
