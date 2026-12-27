import { ACTIVITY_WORD } from '../../lib/keeper-activity'
import type { LookStage } from '../look'
import type { SceneKeeper } from '../scene'
import { spreadOf, type Spacing } from './ambient-plan'
import { canvasDrawing, thingOf, type Paint, type Region } from './canvas'
import { census, disk, flowCount, flowTitle, font, inView, isLit, label, rect } from './canvas-words'
import { amount, type FontAt } from './words'

export { css } from './canvas'
export const followsClock = false

type Pen = CanvasRenderingContext2D
type Person = Extract<Region, { kind: 'keeper' }>
export interface Atmosphere {
  readonly ground: string
  readonly ink: string
  readonly accent: string
  readonly soft: string
  readonly running: string
  readonly text: FontAt
  readonly headline: FontAt
  readonly spacing: Spacing
  readonly landscape: (c: Pen, w: number, h: number) => void
  readonly person: (c: Pen, r: Person, style: Atmosphere, detail: string | null) => void
}

/** The mark has a shape as well as a colour. No queue length, elapsed time
 * or recent delivery changes the activity the host observed. */
export function mark(c: Pen, k: SceneKeeper, x: number, y: number,
  style: Pick<Atmosphere, 'soft' | 'running' | 'accent' | 'ground' | 'text'>, r: number) {
  const { soft, running, accent, ground } = style
  switch (k.activity) {
    case 'turning':
      disk(c, x, y, r, running)
      break
    case 'idle':
      disk(c, x, y, r * 0.79, soft)
      disk(c, x, y, r * 0.79 - 1.25, ground)
      break
    case 'resting':
      c.fillStyle = soft
      for (const dx of [-3, 1]) c.fillRect(x + dx, y - 4, 2, 8)
      break
    case 'down':
      c.fillStyle = accent
      c.fillRect(x - 4, y - 4, 8, 8)
      break
    case 'unobserved':
      label(c, '?', rect(x - 8, y - 8, 16, 16), style.text, 16, soft, 'center')
  }
}

/** Keep detail under the name inside the same hit target. It never pushes
 * the next line down or follows the pointer onto a neighbouring row. */
function entry(p: Paint, region: Region, style: Atmosphere) {
  const { c } = p, { x, y, width, height } = region
  const { ink, soft, accent, text, headline } = style
  const lit = p.stage.lit.value
  const selected = lit?.kind === region.kind && lit.id === thingOf(region).id
  switch (region.kind) {
    case 'keeper':
      style.person(c, region, style, selected || p.light.near === region.keeper.name
        ? ACTIVITY_WORD[region.keeper.activity] : null)
      break
    case 'ask': {
      const { ask } = region
      const count = ask.questionCount > 1 ? `   ·   질문 ${amount(ask.questionCount)}개` : ''
      const by = ask.keeper + count + (ask.canAnswer ? '' : '   ·   읽기 전용')
      label(c, by, rect(x, y + 4, width, 19), text, 14, soft)
      label(c, ask.text, rect(x, y + 23, width, height - 27), headline, 21, selected ? accent : ink, 'left', 'two')
      break
    }
    case 'flow': {
      const { flow } = region
      const detail = !flow.on ? '꺼짐' : !selected ? '' :
        flow.delivered === null ? '전달 미확인' : `24시간  ${flowCount(flow)}건`
      const title = rect(x, y + height / 2 - 22, width, 26)
      label(c, flowTitle(flow), title, text, 18, selected || flow.lost !== null ? accent : ink)
      label(c, detail, rect(x, title.y + 26, width, 18), text, 13, soft)
      break
    }
  }
}

export function ambient(stage: LookStage, style: Atmosphere) {
  const { ground, soft, ink, text, landscape, spacing } = style
  // Fading the whole canvas would make small names unreadable on paper.
  const muted = { ...style, ink: soft, accent: soft, running: soft }
  const heading = font('system-ui, sans-serif', 500)
  return canvasDrawing(stage, (scene, view) => spreadOf(scene, view, spacing), (p, page) => {
    const { c, scene, top, width, height } = p
    const { questions, flows, roster, regions, landscape: sky } = page
    c.fillStyle = ground
    c.fillRect(0, top, width, height)
    if (inView(p, sky)) {
      c.save()
      c.translate(sky.x, sky.y)
      c.beginPath()
      c.rect(0, 0, sky.width, sky.height)
      c.clip()
      landscape(c, sky.width, sky.height)
      c.restore()
    }
    const pending = scene.asks === null ? '질문 미확인'
      : scene.asks.length ? `열린 질문   ${amount(scene.asks.length)}` : '열린 질문이 없습니다'
    const routes = scene.flows === null ? '흐름 미확인'
      : scene.flows.length ? `흐름   ${amount(scene.flows.length)}` : '흐름이 없습니다'
    label(c, pending, questions, heading, 14, soft)
    label(c, routes, flows, heading, 14, soft)
    if (scene.keepers.length === 0) label(c, 'Keeper가 없습니다', roster, heading, 14, soft)
    else {
      label(c, 'Keeper', roster, heading, 15, ink)
      label(c, census(scene), roster, text, 14, soft, 'right')
    }
    for (const r of regions) if (inView(p, r)) entry(p, r, isLit(p, r) ? style : muted)
  })
}
