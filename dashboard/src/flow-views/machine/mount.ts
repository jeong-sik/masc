/** Puts the machine together: a new scene moves its parts, a hand moves its cables, and after that it rests. */

import { arrivals } from '../kit/arrivals'
import { el, keyed, put } from '../kit/elements'
import { facesWith } from '../kit/faces'
import { flowOf, handOn, type Pull } from '../kit/hand'
import { lightingOf } from '../kit/lighting'
import { sheet } from '../kit/sheets'
import { measuring } from '../kit/words'
import type { Drawing, LookStage, StageSize, Thing } from '../look'
import { branchKey, type FlowScene } from '../scene'
import type { Channel } from './board'
import { freshLines, hang, NO_LINES, thicknessFor, trunkPath, type Point, type SeenLines } from './cables'
import { clockIn } from './clock'
import { DOT, drawDisplay, seatsOf, type Seats } from './display'
import { dotsOf, type Dots } from '../kit/pixels/dots'
import { keysIn } from './keys'
import { lettersIn } from './letters'
import { modulesIn } from './modules'
import { boxOf, groundOf, planOf, type Held, type Plan } from './plan'
import { plugsIn } from './plugs'
import { ropeFrom, type Rope } from './rope'
import { UNLIT, hueOf } from './tints'
import { LANDING, TRAVEL, deskShadow, paintCables, paintSparks, tube, type Spark } from './wires'

const SWING_SEC = 1.5
/** How far a cable swings when it is let go or plugged in, against how deep it hangs. */
const SWING = 0.34
const SPARK_GAP = 0.13
const MOST_SPARKS = 7
const YELLOW = ['#FFEA78', '#FFCB12', '#F0AC00'] as const

interface Loose { readonly rope: Rope; readonly from: Point; readonly w: number; readonly tint: number | null; to: Point | null }

export function mount(stage: LookStage): Drawing {
  const layer = el('div', 'layer'), wires = document.createElement('canvas'), light = document.createElement('canvas')
  layer.tabIndex = -1
  wires.className = 'wires'
  light.className = 'light'
  const display = el('div', 'display unit'), glass = el('div', 'glass'), screen = document.createElement('canvas')
  const rackBody = el('div', 'unit'), boardBody = el('div', 'unit'), say = el('div', 'say'), noFlow = el('div', 'nothing'), noKeeper = el('div', 'nothing'), holes = el('div', 'holes')
  glass.append(screen)
  say.hidden = true
  layer.append(el('div', 'grain'), rackBody, boardBody, holes, display, glass, wires, light)
  stage.root.append(layer)
  const wire = wires.getContext('2d'), bright = light.getContext('2d'), onGlass = screen.getContext('2d')
  if (wire === null || bright === null || onGlass === null) throw new Error('no 2d context')

  const measure = measuring(), faces = facesWith(stage.portrait), hand = handOn(layer, stage.hand, stage.wake, stage.signal)
  const channels = keyed<Channel & { readonly i: number }>(layer, ({ i }) => String(i), () => el('div', 'channel'), (c, line) => { line.style.cssText = `left:${c.x - 12}px;top:${c.y}px;width:${c.w + 12}px;height:${c.h}px` })
  const modules = modulesIn(layer, faces, measure), keys = keysIn(layer, faces, measure), plugs = plugsIn(layer), letters = lettersIn(layer, faces, measure), clock = clockIn(layer)
  layer.append(noFlow, noKeeper, say)

  let scene: FlowScene | null = null, size: StageSize | null = null, plan: Plan | null = null, held: Held | null = null, seats: Seats | null = null
  let dots: Dots | null = null, ghost = sheet(1, 1).context, scale = 1, unix = 0, tick = 0
  let lit: Thing | null = null, pull: Pull | null = null, loose: Loose | null = null, last = 0
  let swings = new Map<string, number>(), sparks: Spark[] = [], lines: ReadonlySet<string> | null = null, swung = false, glowing = false
  let seen: SeenLines = NO_LINES

  const fit = (canvas: HTMLCanvasElement, w: number, h: number, by: number) => { canvas.width = Math.round(w * by); canvas.height = Math.round(h * by) }
  const place = (part: HTMLElement, { x, y, w, h }: { readonly x: number; readonly y: number; readonly w: number; readonly h: number }) => { part.style.cssText = `left:${x}px;top:${y}px;width:${w}px;height:${h}px` }

  function newPlan(next: FlowScene, room: StageSize, seconds: number, still: boolean): Plan {
    const resized = room !== size, before = scene
    seen = freshLines(seen, next.flows)
    const { plan: made, held: kept } = planOf(next, room, unix, held, pull !== null, seen.fresh, measure)
    held = kept
    if (resized) {
      scale = Math.min(2, room.dpr)
      for (const canvas of [wires, light]) fit(canvas, room.width, room.height, scale)
      ghost = sheet(wires.width, wires.height).context
      seats = null
    }
    if (resized || plan === null || plan.glass.w !== made.glass.w) { dots = dotsOf(made.glass.w / DOT, made.glass.h / DOT); fit(screen, made.glass.w, made.glass.h, scale) }
    seats = seatsOf(next, made.glass, unix, seats)
    place(rackBody, made.rack); place(boardBody, made.boardBody); place(display, made.display); place(holes, made.board.shelf)
    holes.style.backgroundSize = `${made.board.shelf.step}px ${made.board.shelf.line}px`
    for (const [name, value] of [['left', made.glass.x], ['top', made.glass.y], ['width', made.glass.w], ['height', made.glass.h]] as const) glass.style.setProperty(name, `${value}px`)
    channels.sync(made.board.channels.map((c, i) => ({ ...c, i })))
    modules.place(made.rack, unix, room.dpr)
    keys.place(next, made, unix)
    plugs.place(made)
    letters.place(made.paper, next.asks, unix)
    clock.place(next, made, unix)
    for (const [words, { x, y, w, h }, text] of [
      [noFlow, made.rack, next.flows === null ? '흐름을 모릅니다' : next.flows.length === 0 ? '흐름이 없습니다' : ''],
      [noKeeper, made.boardBody, next.keepers.length === 0 ? 'Keeper가 없습니다' : ''],
    ] as const) { words.hidden = text === ''; put(words, text); words.style.left = `${x + w / 2}px`; words.style.top = `${y + h / 2}px` }
    hand.ground(groundOf(made, next, seats))

    // A cable that was not there a moment ago swings in.
    if (next.flows !== null) {
      const now = new Set<string>()
      for (const { flow, leads } of made.cables.trunks) for (const lead of leads) {
        const key = branchKey(flow, lead.end, lead.keeper)
        now.add(key)
        if (lines !== null && !resized && !still && !lines.has(key)) swings.set(flow, seconds)
      }
      lines = now
    }
    if (!still) sparks = [...sparks, ...arrivals(before, next).flatMap(({ flow, end, count }) => Array.from({ length: Math.min(MOST_SPARKS, count) }, (_, i): Spark => ({ flow, end, at: seconds + i * SPARK_GAP })))]
    scene = next
    size = room
    plan = made
    return made
  }

  function paint(at: Plan, facts: FlowScene, seconds: number): void {
    const shine = lightingOf(facts, lit, pull), without = pull?.grip.kind === 'end' ? pull.grip : null
    wire?.setTransform(scale, 0, 0, scale, 0, 0)
    wire?.clearRect(0, 0, at.width, at.height)
    const shown = at.cables.trunks.map((trunk, i) => {
      const since = swings.get(trunk.flow), u = since === undefined ? 1 : (seconds - since) / SWING_SEC
      return { trunk, path: u >= 1 || trunk.laying ? at.paths[i] ?? [] : trunkPath(trunk, at.cables.floor, SWING * (1 - u) ** 2 * Math.cos(u * 17 + (trunk.end[1] % 7) * 0.1)) }
    })
    if (wire !== null) paintCables(wire, ghost, at, shown, shine, scale, without)
    modules.shine(shine)
    keys.shine(shine)
    plugs.shine(shine, without)
    letters.shine(shine)
  }

  /** The cable in the hand, or one that was let go and is drawn back in. */
  function paintLoose(at: Plan, facts: FlowScene, seconds: number, still: boolean): boolean {
    const c = bright, from = pull === null ? null : flowOf(pull.grip), jack = from === null ? undefined : at.rack.modules.find((m) => m.flow.id === from)?.jack
    if (pull !== null && jack !== undefined) {
      const start: Point = [jack.x, jack.y], end: Point = [pull.x, pull.y], flow = facts.flows?.find((f) => f.id === from), { grip } = pull
      const carried = grip.kind === 'end' ? flow?.receivers.find((r) => r.end.key === grip.end)?.delivered ?? 0 : 0
      if (loose === null || loose.to === null) loose = { rope: ropeFrom(start, end), from: start, w: Math.max(7, thicknessFor(facts, at.width)(carried)), tint: flow?.on === true ? flow.tint : null, to: end }
      loose.to = end
    } else if (loose !== null) loose.to = null
    if (c === null || loose === null) return false
    const moves = still ? false : loose.rope.step(seconds, loose.from, loose.to)
    if (loose.to === null && (still || loose.rope.gone())) { loose = null; return false }
    const { to, from: a } = loose, hue = loose.tint === null ? UNLIT : hueOf(loose.tint)
    const path = still && to !== null ? (to[0] - a[0] > 8 ? hang(a, to, Math.hypot(to[0] - a[0], to[1] - a[1]) * 1.12 + 60) : [a, to]) : loose.rope.path()
    c.save()
    c.beginPath(); c.rect(at.rack.x + at.rack.w, 0, at.boardBody.x - at.rack.x - at.rack.w, at.height); c.clip()
    deskShadow(c, path, loose.w)
    c.restore()
    tube(c, path, loose.w, hue)
    const [x, y] = path.at(-1) ?? a
    c.fillStyle = hue.deep; c.beginPath(); c.arc(x, y, loose.w / 2 + 6, 0, 7); c.fill()
    c.fillStyle = hue.main; c.beginPath(); c.arc(x - 0.5, y - 1, loose.w / 2 + 4, 0, 7); c.fill()
    c.fillStyle = hue.light; c.beginPath(); c.arc(x - 1.5, y - 2, loose.w / 4 + 1.500, 0, 7); c.fill()
    return moves
  }

  function speak(at: Plan): void {
    const refusal = pull?.refusal ?? null
    say.hidden = pull === null || refusal === null
    if (pull === null || refusal === null) return
    put(say, refusal)
    const right = pull.x + 22 + say.offsetWidth > at.width - 8
    say.style.left = `${right ? pull.x - 22 - say.offsetWidth : pull.x + 22}px`
    say.style.top = `${Math.min(at.height - 44, pull.y + 16)}px`
  }

  function lightGlass(facts: FlowScene): void {
    const id = pull !== null ? flowOf(pull.grip) : lit?.kind === 'flow' ? lit.id : null, tint = id === null ? undefined : facts.flows?.find((f) => f.id === id)?.tint
    const back = tint === undefined ? YELLOW : [`color-mix(in oklab, ${hueOf(tint).light}, white 55%)`, hueOf(tint).light, `color-mix(in oklab, ${hueOf(tint).light}, ${hueOf(tint).main} 35%)`]
    back.forEach((colour, i) => { glass.style.setProperty(`--back-${i + 1}`, colour) })
  }

  return {
    draw({ now, unix: time }) {
      const seconds = now / 1000, still = stage.still.value, step = Math.min(0.1, Math.max(0, seconds - last)), next = stage.scene.value, room = stage.size.value, state = hand.state()
      last = seconds
      if (room.width < 1 || room.height < 1) return false
      const ticked = time !== unix
      unix = time
      if (ticked && !still) tick++
      const leaves = ticked && ((held?.board.ended.size ?? 0) > 0 || (seats?.ended.size ?? 0) > 0)
      const changed = next !== scene || room !== size || leaves || plan === null
      const at = changed || plan === null ? newPlan(next, room, seconds, still) : plan
      if (ticked && !changed) { keys.tick(unix); letters.tick(unix); clock.tick(unix) }
      faces.refresh()

      const relit = stage.lit.value !== lit || (state.pull === null) !== (pull === null) || state.pull?.over !== pull?.over, pulls = state.pull !== pull
      // An end that was let go falls back into its key, and the cable swings.
      if (pull !== null && state.pull === null && !still) { const flow = flowOf(pull.grip); if (flow !== null && pull.grip.kind === 'end') { swings.set(flow, seconds); loose = null } }
      lit = stage.lit.value
      pull = state.pull
      if (still) { swings = new Map(); sparks = [] }
      swings = new Map([...swings].filter(([, since]) => seconds - since < SWING_SEC))
      if (changed || relit || swings.size > 0 || swung) paint(at, next, seconds)
      swung = swings.size > 0
      if (pulls) speak(at)

      sparks = sparks.filter((s) => seconds - s.at < TRAVEL + LANDING)
      let moves = false
      if (glowing || pull !== null || loose !== null || sparks.length > 0) {
        bright.setTransform(scale, 0, 0, scale, 0, 0)
        bright.clearRect(0, 0, at.width, at.height)
        paintSparks(bright, at, sparks, seconds)
        moves = paintLoose(at, next, step, still)
        glowing = loose !== null || sparks.length > 0
      }
      if (dots !== null && seats !== null && (changed || ticked || relit || pulls)) {
        if (changed || relit) lightGlass(next)
        drawDisplay(dots, { scene: next, seats, unix, tick, lit, pull, candle: stage.candle })
        dots.flush(onGlass)
      }
      return !still && (swings.size > 0 || sparks.length > 0 || moves || (loose !== null && loose.to === null))
    },
    box: (thing) => plan === null ? null : boxOf(plan, thing),
  }
}
