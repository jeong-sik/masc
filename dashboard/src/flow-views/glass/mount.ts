/** Puts the parts together: a new scene becomes a plan, a plan a picture, and a picture stands until something changes. */

import { arrivals } from '../kit/arrivals'
import { flowOf, handOn, type Pull } from '../kit/hand'
import { lightingOf } from '../kit/lighting'
import { measuring } from '../kit/words'
import { openGl, type Drawing, type LookStage, type StageSize, type Thing } from '../look'
import { directKeeper, type FlowScene } from '../scene'
import type { Beam } from './beams'
import { cartoonOf } from './cartoon'
import { etchFoot, etchPane, type Etching } from './etch'
import { labelsIn, vigilWidth } from './labels'
import { askText } from './letters'
import { lightOn } from './light'
import { dustOf, litNow, pictureOf, pulledBeam, unfinished, waxOn, type Spark } from './picture'
import { boxOf, groundOf, planOf, type Held, type Plan } from './plan'
import type { WindowPlan } from './window'

const FADE_MS = 220
/** Deliveries that come at once leave the window one after another. */
const SPARK_GAP = 0.14
const MOST_SPARKS = 9
const SPARK_LASTS = 6
/** The time of a picture that stands still. The others go on from it. */
const STILL_AT = 40
/** Seconds for which a delivery is new: somebody who looked away for a moment still finds it. */
const NEWS_LASTS = 60
/** Dust alone drifts so slowly that it needs no more pictures than one in this time. */
const CALM_MS = 60
/** So much is drawn between two frames while a window is made. */
const STRIPS_AT_ONCE = 5
const DROPS_AT_ONCE = 5

/** A plan with its glass made, not yet on the wall. */
interface Ready { readonly plan: Plan; readonly held: Held; readonly scene: FlowScene; readonly size: StageSize }

export function mount(stage: LookStage): Drawing {
  const canvas = document.createElement('canvas'), layer = document.createElement('div')
  // Let the stage background show behind the labels until the first frame is ready.
  canvas.hidden = true
  layer.className = 'layer'
  layer.tabIndex = -1
  stage.root.append(canvas, layer)
  const light = lightOn(openGl(canvas, stage.signal, { alpha: false, antialias: false, depth: false, powerPreference: 'low-power' }))
  const measure = measuring()
  const labels = labelsIn(layer, stage.portrait, measure), hand = handOn(layer, stage.hand, stage.wake, stage.signal)

  let scene: FlowScene | null = null, size: StageSize | null = null, unix = 0
  let plan: Plan | null = null, held: Held | null = null
  let work: Generator<void, void> | null = null, ready: Ready | null = null
  /** The labels follow another plan since the last frame. The glass hangs, so there is something to paint. */
  let placed = false, hangs = false
  let asked: { readonly scene: FlowScene; readonly size: StageSize } | null = null
  let glazed = '', etched = new Map<string, string>()
  let lit: Thing | null = null, pull: Pull | null = null
  let news: readonly { readonly flow: string; readonly count: number; readonly at: number }[] = []
  let beams: readonly Beam[] = [], bright: ReadonlyMap<string, number> = new Map(), sparks: Spark[] = []
  let changedAt = -FADE_MS, glow = 0, candle = { x: 0, y: 0 }, last = 0, shownAt = -CALM_MS

  const scaleOf = (room: StageSize) => Math.min(2, room.dpr)

  /** Draws and bakes the window of a plan. It is seen from `hang` on. A new cut of the glass takes several frames. */
  function* glaze(window: WindowPlan, scale: number): Generator<void, void> {
    const shape = JSON.stringify([scale, window.w, window.h, window.panes.map((p) => [p.flow.id, p.flow.tint, p.flow.owner, p.flow.lost === null, p.glow, p.y, p.h, p.cut, p.word.lines.length]), window.foot?.y, window.foot?.quarries.map((q) => [q.flow.id, q.flow.tint, q.kind, q.x, q.y])])
    if (shape !== glazed) {
      const cartoon = cartoonOf(window, scale), colour = cartoon.colour()
      yield
      const lead = cartoon.lead()
      yield
      const cuts = cartoon.cuts()
      yield
      light.glaze(colour, lead, cuts)
      glazed = shape
      etched = new Map()
      yield
    }
    const strips: (() => Etching)[] = [], seen = new Map<string, string>()
    const etchOnce = (key: string, words: string, make: () => Etching) => { if (etched.get(key) !== words) strips.push(make); seen.set(key, words) }
    for (const pane of window.panes) etchOnce(pane.flow.id, JSON.stringify([pane.word, pane.number]), () => etchPane(window, pane, scale))
    const { foot } = window
    if (foot !== null) etchOnce(' foot', JSON.stringify(foot.words), () => etchFoot(window, foot, scale))
    for (let i = 0; i < strips.length; i += STRIPS_AT_ONCE) {
      if (i > 0) yield
      light.etch(strips.slice(i, i + STRIPS_AT_ONCE).map((make) => make()))
    }
    etched = seen
  }

  /** From new facts to a plan that can be shown. What was shown before stands until then. */
  function* prepare(next: FlowScene, room: StageSize): Generator<void, void> {
    const made = { ...planOf(next, room, unix, held, vigilWidth(next, measure), measure), scene: next, size: room }, scale = scaleOf(room)
    // A look that opens shows its words and takes the hand while its glass is still being made.
    if (plan === null) { yield; place(made, 0); yield }
    yield* waited()
    yield* glaze(made.plan.window, scale)
    const wax = waxOn(made.plan, new Map(next.keepers.map((k) => [k.name, k])), scale)
    if (!hangs) for (let i = 0; i < wax.length; i += DROPS_AT_ONCE) { yield; light.wax.pieces(wax.slice(0, i + DROPS_AT_ONCE)) }
    ready = made
  }

  function* waited(): Generator<void, void> { while (!light.ready()) yield }

  /** Shows the glass that was made, and the words with it. */
  function hang(made: Ready, time: number): void {
    if (!hangs || made.size !== size) {
      const { width, height } = made.size, scale = scaleOf(made.size)
      canvas.width = Math.round(width * scale)
      canvas.height = Math.round(height * scale)
      light.resize(width, height, scale)
    }
    light.hang()
    hangs = true
    place(made, time)
  }

  function place(made: Ready, time: number): void {
    const came = made.size === size ? arrivals(scene, made.scene) : []
    ;({ plan, held, scene, size } = made)
    beams = [...plan.light.beams, ...unfinished(plan, scene.laying, new Map(scene.flows?.map((f) => [f.id, f.tint])))]
    sparks = stage.still.value ? [] : [...sparks.filter((s) => time - s.at < SPARK_LASTS), ...came.flatMap(({ flow, end, count }) =>
      Array.from({ length: Math.min(MOST_SPARKS, count) }, (_, i): Spark => ({ key: `${flow}>${end}`, at: time + i * SPARK_GAP })))]
    news = [...news, ...came.map(({ flow, count }) => ({ flow, count, at: unix }))]
    hand.ground(groundOf(plan, scene))
    labels.place(scene, plan)
    placed = true
  }

  function paint(now: number, at: Plan, facts: FlowScene, room: StageSize, sudden: boolean): void {
    const shine = lightingOf(facts, lit, pull), from = pull === null ? null : flowOf(pull.grip)
    const pulled = pull === null ? null : pulledBeam(at, pull, facts.flows?.find((f) => f.id === from)?.tint)
    const all = pulled === null ? beams : [...beams, pulled]
    const before = Math.min(1, (now - changedAt) / FADE_MS)
    light.paint(pictureOf(at, all, new Map(facts.keepers.map((k) => [k.name, k])), shine, light.wax, scaleOf(room)), before)
    light.dust(dustOf(all, shine, bright, sparks))
    bright = litNow(all, shine)
    changedAt = sudden ? now - FADE_MS : now
    labels.shine(at, shine)
  }

  function tell(at: Plan): void {
    news = news.filter((one) => unix - one.at < NEWS_LASTS)
    const fresh = new Map<string, number>()
    for (const { flow, count } of news) fresh.set(flow, (fresh.get(flow) ?? 0) + count)
    labels.news(at, fresh)
  }

  function speak(at: Plan, facts: FlowScene): void {
    if (pull !== null) {
      const { over, refusal, x, y } = pull
      const text = refusal ?? (over === null || showsName(at, over) ? null : over)
      labels.say(text === null ? null : { text, x: x + 16, y: y + 14, refused: refusal !== null })
      return
    }
    labels.say(nameOf(at, facts, lit))
  }

  return {
    draw({ now, unix: time }) {
      const seconds = STILL_AT + now / 1000, still = stage.still.value, state = hand.state()
      const next = stage.scene.value, room = stage.size.value
      if (room.width < 1 || room.height < 1) return false
      const ticked = time !== unix
      unix = time
      // A row is given back some time after its Keeper's last work, so the clock alone can change the plan.
      const leaves = ticked && held !== null && held.seats.ended.size > 0
      if (work === null && (next !== (asked?.scene ?? null) || room !== asked?.size || leaves)) { asked = { scene: next, size: room }; work = prepare(next, room) }
      if (work?.next().done === true) work = null
      if (ready !== null) { hang(ready, seconds); ready = null }
      const changed = placed
      placed = false
      // With less motion nobody else asks for the next frame.
      if (work !== null || next !== asked?.scene || room !== asked.size) stage.wake()
      if (changed || ticked) {
        labels.tick(unix)
        if (plan !== null) tell(plan)
      }
      labels.refreshFaces()
      if (!hangs || plan === null || scene === null || size === null) return false

      const relit = stage.lit.value !== lit || (state.pull === null) !== (pull === null)
      const pulls = state.pull !== pull
      lit = stage.lit.value
      pull = state.pull
      if (changed || relit || pulls) { paint(now, plan, scene, size, still || (pulls && !relit)); speak(plan, scene) }

      const step = Math.min(100, Math.max(0, now - last)) / 1000
      last = now
      const wanted = state.at === null ? 0 : 1, soon = (speed: number) => still ? 1 : 1 - Math.exp(-step * speed)
      if (state.at !== null) candle = glow < 0.02 ? state.at : { x: candle.x + (state.at.x - candle.x) * soon(11), y: candle.y + (state.at.y - candle.y) * soon(11) }
      glow += (wanted - glow) * soon(5)
      const moving = now - changedAt < 2 * FADE_MS || Math.abs(wanted - glow) > 0.01 || (state.at !== null && Math.hypot(state.at.x - candle.x, state.at.y - candle.y) > 0.5) || sparks.some((s) => seconds - s.at < SPARK_LASTS)
      if (!still && !moving && now - shownAt < CALM_MS) return true
      shownAt = now
      light.show({ time: still ? STILL_AT : seconds, mix: still ? 1 : Math.min(1, (now - changedAt) / FADE_MS), hand: { ...candle, glow } })
      if (canvas.hidden) canvas.hidden = false
      return !still
    },
    box: (thing) => plan === null ? null : boxOf(plan, thing),
  }
}

/** Whether the name of this Keeper stands in the picture. */
function showsName({ rows, crowd, light: { sleepers } }: Plan, keeper: string): boolean {
  return rows.some((r) => r.keeper === keeper) || crowd?.named === true
    || sleepers.some(({ receiver: { end } }) => directKeeper(end) === keeper)
}

/** The name of a lit thing that does not show all of it: a folded question, a flow at the foot or with a long name, a Keeper that is only a face or a flame. */
function nameOf(plan: Plan, scene: FlowScene, lit: Thing | null): { readonly text: string; readonly x: number; readonly y: number; readonly refused: boolean } | null {
  if (lit === null) return null
  const box = boxOf(plan, lit)
  if (box === null) return null
  if (lit.kind === 'ask') {
    const ask = plan.strip.letters.some((l) => l.open && l.ask.id === lit.id) ? undefined : scene.asks?.find(({ id }) => id === lit.id)
    return ask === undefined ? null : { text: `${ask.keeper}: ${askText(ask)}`, x: box.x, y: box.y + box.height + 8, refused: false }
  }
  if (lit.kind === 'flow') {
    const flow = [...(plan.window.foot?.quarries ?? []), ...plan.window.panes.filter(({ word }) => word.lines.at(-1)?.endsWith('…'))].find((q) => q.flow.id === lit.id)?.flow
    return flow === undefined ? null : { text: flow.name, x: plan.window.x + plan.window.w + 14, y: box.y - 4, refused: false }
  }
  if (showsName(plan, lit.id)) return null
  const low = box.y + box.height + 40 > plan.height
  return { text: lit.id, x: Math.min(box.x, plan.width - 260), y: low ? box.y - 36 : box.y + box.height + 6, refused: false }
}
