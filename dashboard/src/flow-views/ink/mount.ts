/** Puts the parts together: a new scene becomes a plan, and only what is different in it is painted again. */

import { arrivals } from '../kit/arrivals'
import { flowOf, handOn, type Pull } from '../kit/hand'
import { lightingOf, type Lighting } from '../kit/lighting'
import { measuring } from '../kit/words'
import { openGl, type Drawing, type LookStage, type StageSize, type Thing } from '../look'
import type { FlowScene } from '../scene'
import { boardOn } from './board'
import { easelOn } from './easel'
import { labelsIn } from './labels'
import { liveOn, type Wave } from './live'
import { paintFarRidge } from './mountains'
import { pictureOf, type Thingy } from './picture'
import { boxOf, groundOf, planOf, type Held, type Plan } from './plan'

/** A larger screen gets a slightly softer picture instead of a slow one. */
const MOST_PIXELS = 9e6
/** Flames are painted anew this often: a brush does not flicker faster. */
const FLICKER_MS = 70
const WAVE_GAP_MS = 160
const MOST_WAVES = 6
/** Things thinned with water, while another one is looked at. */
const THIN = 0.15
/** One step of the paper may take this long. */
const PAPER_MS = 12

export function mount(stage: LookStage): Drawing {
  const canvas = document.createElement('canvas'), layer = document.createElement('div')
  canvas.hidden = true
  layer.className = 'layer'
  layer.tabIndex = -1
  stage.root.append(canvas, layer)
  const easel = easelOn(openGl(canvas, stage.signal, { alpha: false, antialias: false, depth: false, preserveDrawingBuffer: true, powerPreference: 'low-power' }))
  const board = boardOn(easel), live = liveOn(easel, board), labels = labelsIn(layer), measure = measuring(), hand = handOn(layer, stage.hand, stage.wake, stage.signal)

  let scene: FlowScene | null = null, size: StageSize | null = null, unix = 0, plan: Plan | null = null, held: Held | null = null
  let paper: Generator<void> | null = null, things: readonly Thingy[] = [], known = '', lit: Thing | null = null, pull: Pull | null = null, light: Lighting | null = null, stale = true
  let waves: readonly Wave[] = [], shownAt = -FLICKER_MS, resized = false, stood = false

  function newRoom(room: StageSize): void {
    const dpr = Math.min(2, room.dpr, Math.sqrt(MOST_PIXELS / (room.width * room.height)))
    // Resizing clears the opaque buffer. The paper takes several frames to make.
    canvas.hidden = true
    canvas.width = Math.round(room.width * dpr)
    canvas.height = Math.round(room.height * dpr)
    resized = size !== null
    paper = easel.makePaper(room.width, room.height, dpr)
    board.resize(room.width, room.height, dpr)
    board.forget()
    held = null
  }

  function newPlan(next: FlowScene, room: StageSize, now: number): void {
    const before = scene
    if (room !== size) newRoom(room)
    const made = planOf(next, room, unix, held, stage.candle, labels.askHeight, measure)
    plan = made.plan
    held = made.held
    scene = next
    size = room
    things = pictureOf(plan, unix)
    board.set(things.map((t) => t.item), now)
    const running = new Set(waves.map((w) => w.key))
    waves = [...waves, ...arrivals(before, next).flatMap(({ flow, end, count }) => {
      const key = `${flow}>${end}`, last = waves.reduce((at, w) => w.key === key ? Math.max(at, w.at + WAVE_GAP_MS) : at, now)
      return Array.from({ length: running.has(key) ? 1 : Math.min(MOST_WAVES, count) }, (_, i): Wave => ({ key, at: last + i * WAVE_GAP_MS }))
    })]
    stale = true
    hand.ground(groundOf(plan, next))
    labels.place(next, plan)
  }

  function shine(at: Plan, facts: FlowScene, sudden: boolean): void {
    light = lightingOf(facts, lit, pull)
    const now = light, dim = new Map(things.map((t) => [t.item.key, now.whole ? t.plain : t.lit(now) ? 1 : THIN * t.plain]))
    board.weigh((key) => dim.get(key) ?? 1, sudden)
    labels.shine(now)
    labels.say(pull !== null
      ? pull.over === null ? null : { text: pull.refusal ?? pull.over, x: pull.x + 18, y: pull.y + 16, refused: pull.refusal !== null }
      : nameOf(at, lit))
  }

  return {
    draw({ now, unix: time }) {
      const still = stage.still.value, next = stage.scene.value, room = stage.size.value, state = hand.state()
      if (room.width < 1 || room.height < 1) return false
      const ticked = time !== unix, faces = next.keepers.map((k) => (stage.candle(k.name) === null ? 0 : 1)).join('')
      unix = time
      // A place is given back some time after the last work of its Keeper, and work that waits grows older.
      const changed = next !== scene || room !== size || faces !== known || (ticked && Math.floor(time) % 10 === 0)
      known = faces
      if (changed) newPlan(next, room, now)
      if (plan === null) return false
      if (changed || ticked) labels.tick(unix)

      // Where everything goes and what it stands on are each work enough for one frame.
      if (!easel.ready() || (changed && paper !== null)) { stage.wake(); return true }
      if (paper !== null) {
        const from = performance.now()
        while (performance.now() - from < PAPER_MS) if (paper.next().done === true) { paper = null; farHills(plan); board.forget(); break }
        if (paper !== null) { stage.wake(); return true }
      }
      if (stale || stage.lit.value !== lit || state.pull !== pull) {
        lit = stage.lit.value
        const pulls = state.pull !== pull
        pull = state.pull
        const flow = pull === null ? null : flowOf(pull.grip)
        if (pulls) live.hold(plan, pull, next.flows?.find((f) => f.id === flow)?.tint ?? 0)
        shine(plan, next, still)
        stale = false
        shownAt = -FLICKER_MS
      }
      if (still) waves = []
      if (still !== stood) { stood = still; shownAt = -FLICKER_MS }
      const busy = board.step(now, still, resized || still)
      if (!busy) resized = false
      const part = board.compose(now), burns = live.burns(plan), moves = busy || waves.length > 0 || (pull !== null && !still)
      if (part !== null || moves || shownAt < 0 || now - shownAt >= FLICKER_MS) {
        waves = live.draw(plan, light ?? lightingOf(next, lit, pull), waves, part, still ? 0 : now, unix, tintOf(next, pull))
        if (canvas.hidden) canvas.hidden = false
        shownAt = now
      }
      // With less motion nobody asks for the next frame but the painting that is not finished.
      if (busy && still) stage.wake()
      return !still && (moves || burns)
    },
    box: (thing) => plan === null ? null : boxOf(plan, thing),
  }

  /** The far hills belong to the sheet: nothing ever changes in them. */
  function farHills(at: Plan): void {
    const { w, foot } = at.room, tall = foot, art = paintFarRidge(w, foot, tall), painted = easel.paint({ x: 0, y: 0, w, h: foot }, art, 1)
    if (painted !== null) { easel.stain(painted); easel.drop(painted) }
  }
}

const tintOf = (scene: FlowScene, pull: Pull | null): number => { const id = pull === null ? null : flowOf(pull.grip); return scene.flows?.find((f) => f.id === id)?.tint ?? 0 }

/** The name of a lit thing that has none where it stands: somebody in a boat, a stone, a hill without room for words. */
function nameOf(plan: Plan, lit: Thing | null): { readonly text: string; readonly x: number; readonly y: number; readonly refused: boolean } | null {
  if (lit === null || lit.kind === 'ask') return null
  const box = boxOf(plan, lit)
  if (box === null) return null
  if (lit.kind === 'keeper') {
    const stand = plan.stands.get(lit.id), name = plan.names.get(lit.id)
    return stand === undefined || (name !== undefined && `${name.head?.head ?? ''}${name.head?.tail ?? ''}${name.own.head}${name.own.tail}` === lit.id) ? null : { text: lit.id, x: box.x, y: stand.lot.row === 'boat' ? box.y - 34 : box.y + box.height + 26, refused: false }
  }
  if (plan.titles.some((t) => t.peak.flow.id === lit.id && !t.lines.join('').includes('…')) || plan.stones.some((s) => s.flow.id === lit.id && s.name !== '')) return null
  const flow = plan.peaks.find((p) => p.flow.id === lit.id)?.flow ?? plan.stones.find((s) => s.flow.id === lit.id)?.flow
  return flow === undefined ? null : { text: flow.delivered === null ? flow.name : `${flow.name} ${flow.delivered.toLocaleString('ko-KR')}`, x: box.x, y: box.y - 36, refused: false }
}
