import type { Paint, Region } from '../kit/canvas'
import { activity, age, census, dim, disk, flowCount, flowTitle, font, inView, label, numberOf, portrait, rect } from '../kit/canvas-words'
import type { Box } from '../look'
import { DAY_SLOTS, HALF_HOUR_SEC, type SceneAsk, type SceneFlow, type SceneKeeper } from '../scene'
import { black, blue, paper, pigments, raster, red, type Press } from './ink'
import type { Band, Page } from './plan'

const headline = font('look-news-display, serif', 900), text = font('look-news-text, sans-serif', 700)
const count = font('look-news-column, look-news-text, sans-serif', 600)
const hours = new Intl.DateTimeFormat('ko-KR', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
const date = new Intl.DateTimeFormat('ko-KR', { year: 'numeric', month: 'long', day: 'numeric' })

function title(p: Paint, mast: Box) {
  const { c, scene } = p, { x, y, width, height } = mast
  const emblem = x + width - 100
  c.fillStyle = black
  c.fillRect(emblem, y, 100, height)
  label(c, '촛불', rect(emblem + 3, y + 2, 94, height / 2), headline, 44, paper, 'center')
  label(c, '일보', rect(emblem + 3, y + height / 2 - 2, 94, height / 2), headline, 44, paper, 'center')
  c.fillStyle = red
  c.fillRect(emblem - 6, y, 5, height)
  if (!scene.asks?.length) {
    label(c, scene.asks === null ? '질문 미확인' : '열린 질문 없음', rect(x, y, 144, height), text, 18, red)
    label(c, census(scene), rect(x + 154, y, width - 274, height), headline, 44, black)
  }
}

function question(p: Paint, r: Box, ask: SceneAsk, lead: boolean, ink: Press, dots: CanvasPattern | null) {
  const { c } = p, { x, y, width, height } = r
  const words = (ask.canAnswer ? '질문' : '읽기 전용') + (ask.askedAt === null ? '' : ' · ' + age(p.unix - ask.askedAt) + ' 전')
  if (!lead) {
    c.fillStyle = black
    c.fillRect(x, y, width, 1)
    portrait(p, ask.keeper, x + 16, y + 18, 13, black, paper)
    label(c, words, rect(x + 35, y, 120, height), text, 13, red)
    label(c, ask.text, rect(x + 158, y, width - 172, height), headline, 21, black)
    return
  }
  const left = x + 116
  ink.candle(p, ask.keeper, x + 53, y, height, dots)
  label(c, date.format(p.unix * 1000), rect(left, y, 182, 24), text, 15, black)
  label(c, words, rect(left + 187, y, 166, 24), text, 16, red)
  label(c, ask.keeper, rect(left + 355, y, width - 496, 24), text, 16, black, 'left', 'name')
  const box = rect(left, y + 25, width - 130, height - 25)
  label(c, ask.text, { ...box, x: box.x - 1.4 }, headline, height * 0.72, '#c65556', 'left', 'two')
  label(c, ask.text, box, headline, height * 0.72, black, 'left', 'two')
}

function ribbon(p: Paint, band: Band, page: Page, dots: CanvasPattern | null) {
  const { c } = p, { legend, columns, flow } = band, { x, y, width, height } = legend
  const colour = pigments[flow.tint] ?? black
  const split = height >= 62
  if (split) {
    c.fillStyle = colour
    c.fillRect(x, y, width, height - 2)
    if (dots) { c.fillStyle = dots; c.fillRect(x, y, width, height - 2) }
    c.fillStyle = '#fff4df'
    c.fillRect(x + 4, y + 2, width - 9, 20)
    label(c, flowTitle(flow), rect(x + 9, y, width - 18, 23), text, 15, black)
    label(c, flowCount(flow), rect(x + 6, y + 21, width - 12, height - 25), count, 93, '#fff4df', 'left', 'figure')
  } else {
    c.fillStyle = colour
    c.fillRect(x, y, 5, height - 1)
    const edge = Math.min(width * 0.47, 118)
    label(c, flowTitle(flow), rect(x + 9, y, width - edge - 10, height), text, 16, black)
    label(c, flowCount(flow), rect(x + width - edge, y, edge - 6, height), count, height * 0.95, black, 'right', 'figure')
  }
  for (const [i, slot] of columns.entries()) {
    if (slot === null) {
      c.fillStyle = '#71375130'
      const step = page.chart.width / DAY_SLOTS
      c.fillRect(page.chart.x + i * step, y + 1, step - 1, height - 2)
      continue
    }
    if (slot.height === 0) {
      c.fillStyle = colour
      c.fillRect(slot.x, slot.y, slot.width * 0.5, 1)
      continue
    }
    const path = new Path2D()
    path.rect(slot.x, slot.y, slot.width, slot.height)
    c.fillStyle = colour
    c.fill(path)
    if (dots) { c.fillStyle = dots; c.fill(path) }
  }
  const places = flow.receivers.map(r => r.end.title)
  const end = places.length === 0 ? '받는 곳 없음' : places.length === 1 ? places[0] ?? '' : `${places[0]} 외 ${places.length - 1}곳`
  const extra = flow.waiting !== null && flow.waiting.count > 0 && height >= 42
  const terminal = page.terminals.find(t => t.flow === flow)
  const anchor = { ...page.endpoints, width: page.endpoints.width - (terminal ? 28 : 0) }
  if (terminal) {
    const x = terminal.x + terminal.width / 2, y = terminal.y + terminal.height / 2
    disk(c, x, y, 8, colour)
    if (flow.canChange) disk(c, x, y, 4, paper)
  }
  label(c, end, rect(anchor.x + 8, y, anchor.width - 15, height - (extra ? 20 : 0)), text, 14, black, 'left', 'two')
  if (extra) label(c, '대기 ' + numberOf(flow.waiting?.count ?? null), rect(anchor.x + 8, y + height - 22, anchor.width - 12, 20), text, 14, red, 'left', 'figure')
}

function brief(p: Paint, r: Box, f: SceneFlow) {
  const { x, y, width, height } = r, { c } = p
  c.fillStyle = f.on ? pigments[f.tint] ?? black : '#837472'
  c.fillRect(x, y + 2, 6, height - 4)
  label(c, flowTitle(f), rect(x + 10, y, width - 86, height), text, 14, black)
  label(c, flowCount(f), rect(x + width - 72, y, 60, height), count, 21, black, 'right', 'figure')
}

function photo(p: Paint, k: SceneKeeper, box: Box, ink: Press) {
  const { c } = p, { x, y, width, height } = box
  const radius = Math.min((height - 32) / 2, width * 0.225), cx = x + radius + 14, cy = y + (height - 20) / 2
  c.fillStyle = black
  c.fillRect(x, y, width, 1)
  disk(c, cx + 3, cy + 2, radius + 1, blue)
  disk(c, cx - 3, cy, radius + 1, red)
  ink.photo(p, k.name, cx, cy, radius)
  const start = cx + radius + 7, n = numberOf(k.backlog)
  const r = rect(start, y, x + width - start - 3, height - 22)
  for (const [delta, colour] of [[-2, red], [2, blue], [0, black]] as const) {
    label(c, n, { ...r, x: r.x + delta }, count, Math.min(height * 0.84, width * 0.51), colour, 'center', 'figure')
  }
  label(c, k.name, rect(x + 9, y + height - 25, width - 18, 24), text, 14, black, 'center', 'name')
}

function byline(p: Paint, k: SceneKeeper, box: Box, quote: boolean) {
  const { c } = p, { x, y, width, height } = box
  c.fillStyle = '#3a192435'
  c.fillRect(x, y, width, 1)
  portrait(p, k.name, x + 14, y + height / 2, 10, black, paper)
  const left = x + Math.min(186, width - 150)
  label(c, k.name, rect(x + 29, y, left - x - 32, height), text, 13, black, 'left', 'name')
  label(c, activity(k, p.unix), rect(left, y, 58, height), text, 12, k.activity === 'turning' ? blue : '#67413e', 'right')
  label(c, numberOf(k.backlog), rect(left + 61, y, 45, height), count, 17, red, 'right', 'figure')
  if (k.contextPct !== null) {
    c.fillStyle = '#59243a36'
    c.fillRect(left + 112, y + 9, 29, 9)
    c.fillStyle = blue
    c.fillRect(left + 112, y + 9, 29 * k.contextPct / 100, 9)
  }
  if (quote && k.tail) label(c, k.tail, rect(left + 149, y, width - (left - x) - 161, height), headline, 14, black)
}

function article(p: Paint, r: Region, page: Page, ink: Press, dots: CanvasPattern | null) {
  if (!inView(p, r)) return
  p.c.save()
  dim(p, r, 0.4)
  if (r.kind === 'ask') question(p, r, r.ask, r.ask === p.scene.asks?.[0], ink, dots)
  if (r.kind === 'flow') {
    const band = page.bands.find(b => b.flow === r.flow)
    if (band) ribbon(p, band, page, dots)
    else brief(p, r, r.flow)
  }
  if (r.kind === 'keeper') {
    if (page.photos.has(r.keeper.name)) photo(p, r.keeper, r, ink)
    else if (r.y >= page.faces.y) {
      const x = r.x + r.width / 2, y = r.y + 27
      disk(p.c, x, y, 18, r.keeper.activity === 'down' ? red : black)
      portrait(p, r.keeper.name, x, y, 16, black, paper)
      if (r.keeper.activity === 'unobserved') label(p.c, '?', rect(x - 12, y - 12, 24, 24), text, 19, paper, 'center')
      label(p.c, r.keeper.name, rect(r.x + 3, r.y + 47, r.width - 6, 17), text, 12, black, 'center', 'name')
    } else byline(p, r.keeper, r, page.quotes.has(r.keeper.name))
  }
  p.c.restore()
}

export function print(p: Paint, page: Page, ink: Press) {
  const { c, scene } = p, { mast, chart, endpoints, ledger, directory } = page
  const bg = c.createLinearGradient(0, 0, p.width, 0)
  bg.addColorStop(0, '#f1cabb')
  bg.addColorStop(0.45, '#ffe8d9')
  bg.addColorStop(0.52, paper)
  bg.addColorStop(1, '#f4d6ca')
  c.fillStyle = bg
  c.fillRect(0, p.top, p.width, p.height)
  const dots = raster(c)
  title(p, mast)
  c.fillStyle = black
  c.fillRect(mast.x, chart.y - 28, mast.width, 3)
  c.fillRect(mast.x, chart.y + chart.height, mast.width, 2)
  const last = endpoints.x + endpoints.width
  if (page.photos.size) {
    c.fillRect(last, chart.y - 28, 2, chart.height + 28)
    label(c, '대기 중인 일', rect(last + 8, chart.y - 25, p.width - last - 25, 25), headline, 17, red)
  }
  if (page.bands.length === 0) {
    const line = scene.flows === null ? '흐름 미확인' : scene.flows.length === 0 ? '아직 흐름이 없습니다' : '지난 하루에 확인된 전달이 없습니다'
    label(c, line, rect(mast.x, chart.y, last - mast.x, chart.height), headline, 32, black, 'center')
  } else {
    label(c, '24시간 전달', rect(mast.x, chart.y - 25, chart.x - mast.x, 25), headline, 17, black)
    label(c, '받는 곳', rect(endpoints.x + 8, chart.y - 25, endpoints.width - 16, 25), headline, 16, black)
    for (let i = 0; i < DAY_SLOTS; i += 6) {
      const time = hours.format((scene.dayStartsAt + i * HALF_HOUR_SEC) * 1000)
      const x = chart.x + chart.width * i / DAY_SLOTS
      label(c, time, rect(x, chart.y - 25, chart.width * 6 / DAY_SLOTS, 25), count, 16, black)
      c.fillStyle = '#38192e28'
      c.fillRect(x, chart.y, 1, chart.height)
    }
  }
  for (const r of page.regions) article(p, r, page, ink, dots)
  label(c, census(scene), rect(mast.x, chart.y + chart.height, 240, 28), text, 14, black)
  if (scene.diskPct !== null) label(c, '디스크 ' + scene.diskPct + '%', rect(last - 160, chart.y + chart.height, 160, 28), text, 13, black, 'right')
  if (directory.height > 0) {
    c.fillStyle = black
    c.fillRect(ledger.x, ledger.y, mast.width, 2)
    if (ledger.width > 0) label(c, '다른 흐름', rect(ledger.x, ledger.y, ledger.width, 27), headline, 16, black)
    if (page.active.length) label(c, 'Keeper   ·   상태   ·   대기   ·   컨텍스트', rect(directory.x, directory.y, directory.width, 27), text, 13, black)
  }
}
