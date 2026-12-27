import { ACTIVITY_WORD } from '../../lib/keeper-activity'
import type { Box } from '../look'
import { mark } from '../kit/ambient'
import { pine } from '../kit/ambient-colours'
import { thingOf, type Paint, type Region } from '../kit/canvas'
import { census, disk, flowCount, flowTitle, font, inView, isLit, label, rect } from '../kit/canvas-words'
import { amount } from '../kit/words'
import type { Programme } from './plan'

const { ground, ink, accent } = pine
const soft = '#aed1bf', warning = '#ff9c8a', brass = '#916a45'
const body = font('look-lodge-body, sans-serif', 400)
const title = font('look-lodge-title, serif', 650)
const lamps = { ...pine, text: body, soft, running: '#ffbd63' }
type Pen = CanvasRenderingContext2D

function panel(c: Pen, { x, y, width, height }: Box, fill: string, edge: string) {
  c.fillStyle = fill
  c.fillRect(x, y, width, height)
  c.strokeStyle = edge
  c.strokeRect(x + 0.5, y + 0.5, width - 1, height - 1)
}

function caption(c: Pen, box: Box, name: string, note: string, marked = false) {
  const { x, y, width, height } = box
  label(c, name, rect(x + 6, y + 1, width - 12, 31), title, 21, ink, 'center')
  label(c, note, rect(x + 6, y + 33, width - 12, 19), body, 14, marked ? warning : accent, 'center')
  c.fillStyle = brass
  c.fillRect(x, y + height - 4, width, 1)
}

function place(p: Paint, r: Region) {
  const { c } = p, { x, y, width, height } = r
  const chosen = p.stage.lit.value
  const selected = chosen?.kind === r.kind && chosen.id === thingOf(r).id
  const reported = r.kind === 'flow' && r.flow.lost !== null
  const near = isLit(p, r)
  const colour = near || selected ? ink : soft
  const edge = selected ? accent : reported ? warning : near && !p.light.whole ? soft : '#345452'
  panel(c, rect(x + 3, y + 3, width - 6, height - 6), reported ? '#46161e' : selected ? '#25413d' : '#102626', edge)
  const inner = width - 32
  switch (r.kind) {
    case 'ask': {
      const { ask } = r
      const info = ask.canAnswer ? '질문 ' + amount(ask.questionCount) : '읽기 전용'
      label(c, ask.keeper, rect(x + 16, y + 12, inner, 19), body, 14, soft, 'left', 'name')
      label(c, ask.text, rect(x + 16, y + 33, inner, height - 66), title, 17, colour, 'left', 'two')
      label(c, info, rect(x + 16, y + height - 29, inner, 20), body, 13, accent, 'right')
      break
    }
    case 'flow': {
      const { flow } = r
      label(c, flowTitle(flow), rect(x + 16, y + 10, inner, 28), title, 17, colour)
      const note = flow.lost ? flow.lost.why : !flow.on ? '꺼짐'
        : flow.delivered === null ? '전달 미확인' : `24시간   ${flowCount(flow)}건`
      label(c, note, rect(x + 16, y + 39, inner, height - 49), body, 14, reported ? warning : soft, 'left', 'two')
      break
    }
    case 'keeper': {
      const { keeper } = r
      const lamp = x + 20, mid = y + height / 2
      disk(c, lamp, mid, 11, '#060e10')
      mark(c, keeper, lamp, mid, lamps, 5)
      label(c, keeper.name, rect(x + 38, mid - 25, width - 49, 26), title, 16, colour, 'left', 'name')
      label(c, ACTIVITY_WORD[keeper.activity], rect(x + 38, mid + 4, width - 49, 20), body, 13,
        keeper.activity === 'turning' ? accent : soft)
    }
  }
}

function proscenium(c: Pen, box: Box, poster: HTMLImageElement) {
  const { x, y, width, height } = box
  panel(c, box, '#360c17', brass)
  if (!poster.complete || !poster.naturalWidth) return
  const w = height * poster.naturalWidth / poster.naturalHeight
  c.drawImage(poster, x + (width - w) / 2, y, w, height)
}

export function show(p: Paint, layout: Programme, poster: HTMLImageElement) {
  const { c, scene, top, height, width } = p
  const { screen, questions, people, transmissions, failures } = layout
  const drape = c.createLinearGradient(0, 0, width, 0)
  drape.addColorStop(0, '#721326')
  drape.addColorStop(0.085, ground)
  drape.addColorStop(0.915, ground)
  drape.addColorStop(1, '#721326')
  c.fillStyle = drape
  c.fillRect(0, top, width, height)
  if (inView(p, screen)) proscenium(c, screen, poster)
  const issues = failures !== null && failures > 0
  const routes = scene.flows === null ? '흐름 미확인' : `흐름 ${amount(scene.flows.length)}개`
  caption(c, transmissions, '전송 기록', issues ? `${routes}   ·   미전달 기록 ${amount(failures)}개` : routes, issues)
  caption(c, questions, '열린 질문', scene.asks === null ? '질문 미확인' : `${amount(scene.asks.length)}건`)
  caption(c, people, '심야극장', scene.keepers.length ? census(scene) : 'Keeper가 없습니다')
  for (const r of layout.regions) if (inView(p, r)) place(p, r)
}
