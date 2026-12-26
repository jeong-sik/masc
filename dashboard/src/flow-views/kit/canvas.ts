/** Scrollable pictures. The same rectangles drive the drawing, cards, keyboard and pointer. */
import type { Box, Drawing, Frame, LookStage, Thing } from '../look'
import type { FlowScene, SceneAsk, SceneFlow, SceneKeeper } from '../scene'
import { el } from './elements'
import { handOn, type Ground, type HandState } from './hand'
import { lightingOf, type Lighting } from './lighting'
import { arrivals, type Arrival } from './arrivals'

export type Region = Box & (
  | { readonly kind: 'keeper'; readonly keeper: SceneKeeper }
  | { readonly kind: 'flow'; readonly flow: SceneFlow }
  | { readonly kind: 'ask'; readonly ask: SceneAsk }
)

/** A separate handle at the end of an existing line. It never denotes a Keeper. */
export interface Terminal extends Box {
  readonly flow: SceneFlow
  readonly end: string
}

export interface Layout {
  readonly height: number
  readonly regions: readonly Region[]
  readonly terminals?: readonly Terminal[]
}

export interface View {
  readonly width: number
  readonly height: number
}

export interface Paint extends View, Frame, HandState {
  readonly c: CanvasRenderingContext2D
  readonly top: number
  readonly scene: FlowScene
  readonly stage: LookStage
  readonly light: Lighting
  /** Delivered since the preceding scene, never simulated or replayed on first load. */
  readonly arriving: readonly Arrival[]
  readonly progress: number
}

export function thingOf(place: Region): Thing {
  switch (place.kind) {
    case 'ask': return { kind: 'ask', id: place.ask.id }
    case 'keeper': return { kind: 'keeper', id: place.keeper.name }
    case 'flow': return { kind: 'flow', id: place.flow.id }
  }
}

export const inside = (box: Box, x: number, y: number) =>
  x >= box.x && x < box.x + box.width && y >= box.y && y < box.y + box.height

export const findRegion = (layout: Layout, thing: Thing) => layout.regions.find(place =>
  place.kind === thing.kind && thingOf(place).id === thing.id)

export function canvasGround(layout: Layout, view: View, top: () => number): Ground {
  // Captured events can arrive outside the canvas. Clip before translating
  // into the page, or a release over the toolbar can reach a scrolled-out row.
  const viewport = { x: 0, y: 0, width: view.width, height: view.height }
  function hit<T extends Box>(items: readonly T[] | undefined, x: number, y: number): T | undefined {
    if (!inside(viewport, x, y)) return undefined
    const pageY = y + top()
    return items?.find(item => inside(item, x, pageY))
  }
  const endAt = (x: number, y: number) => hit(layout.terminals, x, y)
  const itemAt = (x: number, y: number) => hit(layout.regions, x, y)
  return {
    keepers: layout.regions.flatMap(r => r.kind === 'keeper' ? [r.keeper.name] : []),
    thingAt(x, y) {
      const terminal = endAt(x, y)
      if (terminal) return { kind: 'flow', id: terminal.flow.id }
      const item = itemAt(x, y)
      return item ? thingOf(item) : null
    },
    keeperAt(x, y) {
      if (endAt(x, y)) return null
      const r = itemAt(x, y)
      return r?.kind === 'keeper' ? r.keeper.name : null
    },
    gripAt(x, y) {
      const end = endAt(x, y)
      if (end) return end.flow.canChange ? { kind: 'end', flow: end.flow.id, end: end.end } : null
      const r = itemAt(x, y)
      return r?.kind === 'flow' && r.flow.canChange ? { kind: 'flow', id: r.flow.id } : null
    },
  }
}

export const css = `
.scroll{position:absolute;inset:0;overflow:auto;overscroll-behavior:contain}
canvas{position:sticky;top:0;display:block;width:100%}
canvas.can{cursor:pointer}
canvas.holds{cursor:grab}
canvas.pulling{cursor:grabbing}`

/** Only viewport pixels are allocated, including when the list extends over many screens. */
export function canvasDrawing<P extends Layout>(
  stage: LookStage,
  plan: (scene: FlowScene, view: View, previous: P | null) => P,
  paint: (p: Paint, layout: P) => void,
  journeyMs = 0,
): Drawing {
  const canvas = el('canvas', '')
  if (!(canvas instanceof HTMLCanvasElement)) throw new Error('missing canvas')
  canvas.tabIndex = -1
  const page = el('div', 'page', canvas), scroll = el('div', 'scroll', page)
  stage.root.append(scroll)
  const c = canvas.getContext('2d')
  if (!c) throw new Error('no 2D canvas')
  const hand = handOn(canvas, stage.hand, stage.wake, stage.signal)
  const top = () => scroll.scrollTop
  let layout: P | null = null, was: FlowScene | null = null
  let area: View | null = null, arriving: readonly Arrival[] = [], started = 0
  scroll.addEventListener('scroll', () => {
    if (layout && area) hand.ground(canvasGround(layout, area, top))
    stage.wake()
  }, { passive: true, signal: stage.signal })
  const target = (thing: Thing) => layout === null ? undefined : findRegion(layout, thing)
  return {
    box(thing) {
      const r = target(thing)
      return r ? { x: r.x, y: r.y - top(), width: r.width, height: r.height } : null
    },
    reveal(thing) {
      const r = target(thing)
      if (!r) return
      if (r.y < top()) scroll.scrollTop = r.y
      else if (r.y + r.height > top() + scroll.clientHeight) scroll.scrollTop = r.y + r.height - scroll.clientHeight
    },
    draw(frame) {
      const size = stage.size.value, scene = stage.scene.value
      if (size.width < 1 || size.height < 1) return false
      const { height, dpr } = size
      const changed = scene !== was
      if (changed) {
        if (journeyMs > 0 && !stage.still.value) {
          const fresh = arrivals(was, scene)
          if (fresh.length > 0) { arriving = fresh; started = frame.now }
        }
        was = scene
      }
      if (!layout || changed || area?.height !== height || area.width !== scroll.clientWidth) {
        area = { width: size.width, height }
        layout = plan(scene, area, layout)
        page.style.height = `${layout.height}px`
        canvas.style.height = `${height}px`
        // Non-overlay scrollbars consume part of the stage.
        if (scroll.clientWidth !== area.width) {
          area = { width: scroll.clientWidth, height }
          layout = plan(scene, area, layout)
          page.style.height = `${layout.height}px`
        }
        hand.ground(canvasGround(layout, area, top))
      }
      const width = scroll.clientWidth, w = Math.round(width * dpr), h = Math.round(height * dpr)
      if (width <= 0) return false
      if (canvas.width !== w) canvas.width = w
      if (canvas.height !== h) canvas.height = h
      const moving = hand.state(), light = lightingOf(scene, stage.lit.value, moving.pull)
      const progress = stage.still.value || journeyMs === 0 ? 1 : Math.min(1, (frame.now - started) / journeyMs)
      if (progress >= 1) arriving = []
      c.setTransform(w / width, 0, 0, h / height, 0, 0)
      c.clearRect(0, 0, width, height)
      c.save()
      c.translate(0, -top())
      paint({ ...frame, ...moving, width, height, top: top(), c, scene, stage, light, arriving, progress }, layout)
      c.restore()
      if (moving.pull) {
        const { grip, x, y } = moving.pull
        const start = grip.kind === 'end'
          ? layout.terminals?.find(t => t.flow.id === grip.flow && t.end === grip.end)
          : grip.kind === 'flow' ? target(grip) : null
        if (start) {
          c.save()
          c.beginPath()
          c.moveTo(start.x + start.width / 2, start.y + start.height / 2 - top())
          c.lineTo(x, y)
          c.lineWidth = 5
          c.strokeStyle = '#151723'
          c.stroke()
          c.lineWidth = 3
          c.strokeStyle = light.near ? '#66ffbe' : '#fff1a1'
          c.setLineDash([7, 5])
          c.stroke()
          c.restore()
        }
        const reason = moving.pull.refusal
        if (reason !== null) {
          c.save()
          c.font = '600 14px system-ui, sans-serif'
          const span = Math.min(width - 12, c.measureText(reason).width + 24)
          const left = Math.max(6, Math.min(width - span - 6, x - span / 2))
          const above = y >= 52 ? y - 48 : y + 16
          c.fillStyle = '#3b1120'
          c.fillRect(left, above, span, 32)
          c.fillStyle = '#fff8da'
          c.textAlign = 'center'
          c.textBaseline = 'middle'
          c.fillText(reason, left + span / 2, above + 16, span - 16)
          c.restore()
        }
      }
      return arriving.length > 0
    },
  }
}
