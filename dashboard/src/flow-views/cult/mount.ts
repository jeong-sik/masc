/**
 * Puts the parts together. Four canvases lie over each other: the hall with its wax, fire, those who stand there, and
 * the hand. Each is painted only when what it shows has changed, and fire a dozen times a second.
 */

import type { Flame } from '../candle'
import { arrivals } from '../kit/arrivals'
import { flowOf, handOn, type Pull } from '../kit/hand'
import { lightingOf, type Lighting } from '../kit/lighting'
import { measuring } from '../kit/words'
import type { Drawing, LookStage, StageSize, Thing } from '../look'
import type { FlowScene } from '../scene'
import { frontKey, paintSouls } from './candles'
import { DELIVERY_LASTS, paintDelivery, paintFlame, type Delivery } from './flames'
import { paintHall } from './hall-paint'
import { hallOf, type Held } from './hall'
import { paintLetters } from './letters'
import { boxOf, groundOf, planOf, type Plan } from './plan'
import type { Run } from './runs'
import { spritesOf } from '../kit/candles/sprites'
import { cutStone, stoneKey, type Stone } from './stone'
import { strandOf } from './strand'
import { spokenName, wordsIn } from './words'
import { gleam } from './wax'
import { paintHand } from './touch'

const FADE_SEC = 0.16
/** Fire is slow: this often is enough. */
const FIRE_MS = 78
const MOST_LUMPS = 5
const LUMP_GAP_SEC = 0.17

export function mount(stage: LookStage): Drawing {
  const canvas = () => {
    const made = document.createElement('canvas'), context = made.getContext('2d')
    if (context === null) throw new Error('no 2d context')
    stage.root.append(made)
    return context
  }
  const back = canvas(), fire = canvas(), front = canvas(), top = canvas(), layer = document.createElement('div')
  layer.className = 'layer'
  layer.tabIndex = -1
  stage.root.append(layer)
  const measure = measuring(), sprites = spritesOf(stage.candle), words = wordsIn(layer, measure), hand = handOn(layer, stage.hand, stage.wake, stage.signal), strand = strandOf()
  const flameOf = (keeper: string): Flame => stage.candle(keeper)?.flame ?? 'ember'

  let scene: FlowScene | null = null, size: StageSize | null = null, unix = 0, scale = 1
  let plan: Plan | null = null, held: Held | null = null, stone: Stone | null = null, stoneIs = '', frontIs = '', backIs = '', stoneNow = '', frontNow = '', backNow = '', fades = false, plain = new Set<string>()
  let lit: Thing | null = null, pull: Pull | null = null, shine: Lighting = lightingOf({ dayStartsAt: 0, keepers: [], groups: [], flows: null, asks: null, diskPct: null, laying: [] }, null, null)
  let deliveries: Delivery[] = [], glow = new Map<string, number>(), last = 0, firedAt = -FIRE_MS, wasStill = false, opening = 0, topIsDrawn = false

  const shows = (run: Run) => !run.far || (!shine.whole && shine.line(run.flow, [run.keeper]))
  const wants = {
    flow: (id: string) => shine.flow(id),
    soul: (name: string) => shine.keeper(name),
    run: (run: Run) => shine.line(run.flow, [run.keeper]) && !(pull?.grip.kind === 'end' && pull.grip.flow === run.flow && pull.grip.end === run.end),
  }
  const light = (key: string) => glow.get(key) ?? 1

  function everyLight(at: Plan): Map<string, boolean> {
    const all = new Map<string, boolean>([['hall', shine.whole]])
    for (const moon of at.moons) all.set(`f ${moon.flow.id}`, wants.flow(moon.flow.id))
    for (const soul of at.souls) all.set(`k ${soul.name}`, wants.soul(soul.name))
    for (const run of at.runs) all.set(`r ${run.id}`, run.far ? !shine.whole && wants.run(run) : wants.run(run))
    for (const letter of at.letters) all.set(`a ${letter.ask.id}`, shine.ask(letter.ask))
    all.set('more', scene?.asks?.some((ask) => at.more?.asks.includes(ask.id) === true && shine.ask(ask)) === true)
    return all
  }

  /** Everything goes a step towards the light it should have. True while something is still on its way. */
  function relight(at: Plan, dt: number): boolean {
    let moves = false
    const next = new Map<string, number>()
    for (const [key, on] of everyLight(at)) {
      const goal = on ? 1 : 0, was = glow.get(key) ?? goal, gone = Math.abs(goal - was) < 0.04 ? goal : was + (goal - was) * dt
      if (gone !== was) moves = true
      next.set(key, gone)
    }
    glow = next
    return moves
  }

  function newPlan(next: FlowScene, room: StageSize, seconds: number): void {
    if (room !== size) {
      scale = Math.min(2, room.dpr)
      for (const { canvas: sheet } of [back, fire, front, top]) { sheet.width = Math.round(room.width * scale); sheet.height = Math.round(room.height * scale) }
      for (const g of [back, fire, front, top]) g.setTransform(scale, 0, 0, scale, 0, 0)
      sprites.forget(scale)
      stoneIs = ''; frontIs = ''; backIs = ''
    }
    const came = arrivals(scene, next)
    deliveries = stage.still.value ? [] : [...deliveries.filter((d) => seconds - d.at < DELIVERY_LASTS), ...came.flatMap(({ flow, end, count }) => Array.from({ length: Math.min(MOST_LUMPS, count) }, (_, i) => ({ flow, end, at: seconds + i * LUMP_GAP_SEC })))]
    const made = planOf(next, room, unix, held, measure, stage.candle, pull !== null)
    plan = made.plan
    held = made.held
    stoneNow = stoneKey(plan, flameOf)
    backNow = `${stoneNow}${JSON.stringify([plan.moons.map((m) => [m.x, m.y, m.r, m.flow.day, m.flow.on, m.flow.canChange, m.flow.lost?.at]), plan.runs.map((r) => [r.id, r.w, r.points.at(-1), r.far, r.dry, r.torn?.l])])}`
    frontNow = `${frontKey(plan)}${JSON.stringify([plan.letters, plan.more])}`
    scene = next
    size = room
    hand.ground(groundOf(plan, next, shows))
    if (opening > 0) words.place(next, plan, unix)
  }

  function paintBack(at: Plan): void {
    if (stone === null || stoneNow !== stoneIs) { stone = cutStone(at, scale, flameOf); stoneIs = stoneNow }
    paintHall(back, at, stone, { hall: light('hall'), flow: (id) => light(`f ${id}`), run: (run) => run.far ? glow.get(`r ${run.id}`) ?? 0 : light(`r ${run.id}`), wound: (flow, keeper) => light(`r ${at.runs.find((r) => r.flow === flow && r.keeper === keeper)?.id}`) })
  }

  function paintFront(at: Plan): void {
    front.clearRect(0, 0, at.width, at.height)
    paintSouls(front, at, sprites, { soul: (name) => light(`k ${name}`), share: (flow, keeper) => { const run = at.runs.find((r) => r.flow === flow && r.keeper === keeper); return run === undefined ? Math.min(light(`f ${flow}`), light(`k ${keeper}`)) : run.far ? light(`k ${keeper}`) : light(`r ${run.id}`) } })
    paintLetters(front, at, sprites, stage.candle, { letter: (letter) => light(`a ${letter.ask.id}`), more: light('more') })
  }

  function speak(at: Plan, facts: FlowScene): void {
    if (pull?.refusal !== undefined && pull.refusal !== null) words.say({ text: pull.refusal, x: Math.min(pull.x + 20, at.width - 230), y: Math.min(pull.y + 18, at.height - 40), refused: true })
    else words.say(spokenName(facts, at, pull === null ? lit : pull.over === null ? null : { kind: 'keeper', id: pull.over }, measure))
  }

  return {
    draw({ now, unix: time }) {
      const seconds = now / 1000, still = stage.still.value, state = hand.state(), next = stage.scene.value, room = stage.size.value, dt = Math.min(0.1, Math.max(0, now - last) / 1000)
      if (room.width < 1 || room.height < 1) return false
      last = now
      layer.classList.toggle('still', still)
      const ticked = time !== unix, learned = [...plain].some((name) => stage.candle(name) !== null)
      unix = time
      if (learned) { sprites.forget(scale); stoneIs = ''; frontIs = ''; backIs = '' }
      // It is built in four frames, so that none of them holds the page: who stands where, the plan, the hall with its words, and those who stand there.
      if (held === null) {
        held = hallOf(next, room, unix, null)
        stage.wake()
        return true
      }
      const isNew = next !== scene || room !== size, replanned = isNew || ticked || learned
      if (replanned) {
        newPlan(next, room, seconds)
        plain = new Set(next.keepers.filter((k) => stage.candle(k.name) === null).map((k) => k.name))
      }
      if (plan === null) return false
      if (opening < 2) {
        opening++
        if (opening === 2) { words.place(next, plan, unix); paintBack(plan); backIs = backNow }
        stage.wake()
        return true
      }

      const turned = isNew || stage.lit.value !== lit || state.pull !== pull, pulls = state.pull !== null
      if (turned) {
        if (pull !== null && !pulls) strand.end()
        lit = stage.lit.value
        pull = state.pull
        shine = lightingOf(next, lit, pull)
        words.shine(shine)
        speak(plan, next)
      }
      if (turned || replanned || fades) fades = relight(plan, still ? 1 : Math.min(1, dt / FADE_SEC * 1.6))
      if (fades || backNow !== backIs) { paintBack(plan); backIs = backNow }
      if (fades || frontNow !== frontIs) { paintFront(plan); frontIs = frontNow }

      deliveries = deliveries.filter((d) => seconds - d.at < DELIVERY_LASTS)
      const wet = plan.runs.some((r) => r.wet && !r.far), burns = plan.souls.some((s) => s.flame !== null), brings = deliveries.length > 0 && !still
      if (isNew || ticked || fades || brings || still !== wasStill || now - firedAt >= FIRE_MS) {
        firedAt = now
        wasStill = still
        fire.clearRect(0, 0, plan.width, plan.height)
        fire.lineCap = 'round'
        if (!still) for (const run of plan.runs) if (run.wet && !run.far && light(`r ${run.id}`) > 0.6) gleam(fire, run, seconds)
        if (!still) for (const delivery of deliveries) paintDelivery(fire, plan, delivery, seconds)
        for (const soul of plan.souls) paintFlame(fire, soul, sprites, still ? 3.2 : seconds, light(`k ${soul.name}`))
      }
      const swings = pull !== null && strand.step(plan, pull, dt, still)
      topIsDrawn = paintHand(top, plan, { laying: next.laying, lit, pull, shine, shows, sprites, strand, seconds: still ? null : seconds, light: (name) => light(`k ${name}`) }, topIsDrawn, next.flows?.find((f) => f.id === (pull === null ? null : flowOf(pull.grip)))?.tint ?? 0)
      return !still && (burns || wet || brings || fades || swings)
    },
    box: (thing) => plan === null ? null : boxOf(plan, thing),
  }
}
