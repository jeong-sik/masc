/** Puts the parts together: a new scene becomes a plan, and what belongs to it is drawn once and stands until it changes. */

import { arrivals } from '../kit/arrivals'
import { el } from '../kit/elements'
import { facesWith } from '../kit/faces'
import { flowOf, handOn, type Pull } from '../kit/hand'
import { lightingOf, type Lighting } from '../kit/lighting'
import { measuring } from '../kit/words'
import type { Drawing, LookStage, StageSize, Thing } from '../look'
import type { FlowScene } from '../scene'
import { HEAT_BAR } from './colours'
import { drawSkyline, finishSky } from './day-light'
import { gaugesIn } from './gauges'
import { shining } from './glow'
import { labelsIn } from './labels'
import { sharesOf } from './lit'
import { motionOn, STILL_AT, TRAVEL_LASTS, type Travel } from './motion'
import { drawNet, tornIn } from './net'
import { boxOf, groundOf, planOf, slotAt, type Held, type Plan } from './plan'
import { wayTo, type Point, type Spill } from './streams'

/** The light of the skyline ends this far under its ground. */
const SKY_FOOT = 40
/** Flames and embers alone need no more pictures than one in this time. */
const CALM_MS = 80
/** Deliveries that come at once leave one after another. */
const TRAVEL_GAP = 0.13
const MOST_TRAVELS = 9

interface Loose { readonly points: readonly Point[]; readonly tint: number; readonly firm: boolean }

export function mount(stage: LookStage): Drawing {
  const layer = el('div', 'layer'), veils = [el('i', 'veil'), el('i', 'veil'), el('i', 'veil'), el('i', 'veil'), el('i', 'veil')], sky = shining('sky'), net = shining('net'), motion = motionOn(stage.candle)
  layer.tabIndex = -1
  layer.style.setProperty('--heat', HEAT_BAR)
  stage.root.append(sky.canvas, net.canvas, ...veils, layer, motion.canvas)
  const measure = measuring(), faces = facesWith(stage.portrait), labels = labelsIn(layer, faces, measure), gauges = gaugesIn(layer, faces, measure), hand = handOn(layer, stage.hand, stage.wake, stage.signal)

  let scene: FlowScene | null = null, size: StageSize | null = null, plan: Plan | null = null, held: Held | null = null, unix = 0
  let lit: Thing | null = null, pull: Pull | null = null, slot: number | null = null, shine: Lighting | null = null
  let travels: Travel[] = [], spills: readonly Spill[] = [], flames = '', keepers: ReadonlyMap<string, FlowScene['keepers'][number]> = new Map(), shownAt = -Infinity

  function newPlan(next: FlowScene, room: StageSize, seconds: number): void {
    if (size === null || room.width !== size.width || room.height !== size.height || room.dpr !== size.dpr) {
      motion.resize(room.width, room.height)
      net.resize(room.width, room.height, Math.min(2, room.dpr))
      held = null
    }
    const came = arrivals(scene, next), made = planOf(next, room, unix, held, measure), floor = made.plan.head.floor
    if (size !== room || plan?.head.floor !== floor) sky.resize(room.width, floor + SKY_FOOT, Math.min(2, room.dpr))
    plan = made.plan
    held = made.held
    scene = next
    size = room
    keepers = new Map(next.keepers.map((k) => [k.name, k]))
    const { threads } = plan
    // Those still on their way go on along the way as it is now.
    travels = stage.still.value ? [] : travels.flatMap((t) => { const thread = seconds - t.at > TRAVEL_LASTS ? undefined : threads.find((o) => o.flow === t.thread.flow && o.end === t.thread.end && o.keeper === t.thread.keeper); return thread === undefined ? [] : [{ ...t, thread }] })
    if (!stage.still.value) for (const { flow, end, count } of came) {
      const ways = threads.filter((t) => t.flow === flow && t.end === end)
      for (let i = 0; i < Math.min(MOST_TRAVELS, count) && ways.length > 0; i++) { const thread = ways[(i * 7) % ways.length]; if (thread !== undefined) travels.push({ thread, at: seconds + i * TRAVEL_GAP }) }
    }
    hand.ground(groundOf(plan, next.keepers))
    labels.place(next, plan)
    gauges.place(next, plan)
  }

  function paint(at: Plan, facts: FlowScene, skyToo: boolean): void {
    shine = lightingOf(facts, lit, pull)
    const now = shine, share = sharesOf(at, facts.flows ?? [], now, pull === null ? lit : null), bottom = at.head.floor + SKY_FOOT
    const torn = tornIn(at, now)
    spills = torn.spills
    if (skyToo) sky.paint((o) => { drawSkyline(o, at, share) }, [[5, 0.75], [3, 0.6]], (page) => { finishSky(page, at, bottom, at.head.skyline !== null) })
    net.paint((o) => { drawNet(o, at, torn.stubs, now, share, keepers, stage.candle) }, [[5, 0.75], [2, 0.42]])
    labels.shine(now)
    gauges.shine(now)
  }

  function speak(at: Plan, facts: FlowScene): void {
    if (pull !== null) {
      const { over, refusal, x, y } = pull
      const named = refusal === null && at.seats.some((s) => s.keeper === over && s.named)
      labels.say(over === null || named ? null : { text: refusal ?? over, x: x + 18, y: y + 16, refused: refusal !== null })
      return
    }
    const box = lit === null ? null : boxOf(at, lit)
    if (lit === null || box === null) { labels.say(null); return }
    const { id } = lit
    const text = lit.kind === 'keeper' ? at.seats.some((s) => s.keeper === id && s.named) ? null : id
      : lit.kind === 'flow' ? at.column.chips.some((c) => c.flow.id === id && c.nameWidth === 0) ? facts.flows?.find((f) => f.id === id)?.name ?? null : null
        : at.head.asks.find((a) => a.ask.id === id && a.folded)?.ask.keeper ?? null
    labels.say(text === null ? null : { text, x: box.x, y: box.y > 60 ? box.y - 30 : box.y + box.height + 4, refused: false })
  }

  function veil(at: Plan): void {
    const { skyline, floor } = at.head, rows = at.column.rows, first = rows[0], last = rows.at(-1)
    const put = (i: number, x: number, y: number, w: number, h: number) => { const v = veils[i]; if (v !== undefined) v.style.cssText = `left:${x}px;top:${y}px;width:${Math.max(0, w)}px;height:${h}px` }
    for (const v of veils) v.hidden = slot === null
    if (slot === null || skyline === null) return
    const from = skyline.x + slot * skyline.pitch, to = from + skyline.pitch
    put(0, 0, 0, from, floor + SKY_FOOT)
    put(1, to, 0, at.width - to, floor + SKY_FOOT)
    if (first === undefined || last === undefined) return
    put(4, first.x + first.w + 4, first.y - 10, at.width, at.height)
    const { x, step } = first.graph, high = last.y + last.h - first.y
    put(2, x - 2, first.y, slot * step + 1, high)
    put(3, x + (slot + 1) * step - 1, first.y, (47 - slot) * step + 3, high)
  }

  /** The line in the hand, and lines the server has not answered yet. */
  function looseLines(at: Plan, facts: FlowScene): readonly Loose[] {
    const startOf = (flow: string) => { const row = at.column.rows.find((r) => r.flow.id === flow) ?? at.column.chips.find((c) => c.flow.id === flow); return row === undefined ? null : { x: at.side + (at.column.rows[0]?.w ?? row.w) + 6, y: row.y + row.h / 2, tint: row.flow.tint } }
    const lines = facts.laying.flatMap(({ flow, keeper }): Loose[] => {
      const start = startOf(flow), seat = at.seats.find((s) => s.keeper === keeper)
      return start === null || seat === undefined ? [] : [{ points: wayTo(start.x, start.y, seat.face.x - seat.face.r, seat.face.y), tint: start.tint, firm: false }]
    })
    const flow = pull === null ? null : flowOf(pull.grip), start = flow === null ? null : startOf(flow)
    if (pull === null || start === null) return lines
    const { over, takes } = pull, seat = over !== null && takes.has(over) ? at.seats.find((s) => s.keeper === over) : undefined
    const to = seat === undefined ? { x: pull.x, y: pull.y } : { x: seat.face.x - seat.face.r * 0.9, y: seat.face.y }
    return [...lines, { points: wayTo(start.x, start.y, to.x, to.y), tint: start.tint, firm: true }]
  }

  return {
    draw({ now, unix: time }) {
      const seconds = now / 1000, still = stage.still.value, state = hand.state(), next = stage.scene.value, room = stage.size.value
      if (room.width < 1 || room.height < 1) return false
      const ticked = time !== unix, resized = room !== size, moreFlows = next.flows !== scene?.flows
      unix = time
      // A place is given back some time after its Keeper's last work, so the clock alone can change the plan.
      const changed = next !== scene || resized || (ticked && held !== null && (held.full || held.crew.cells.ended.size > 0))
      if (changed || ticked) { labels.tick(unix); gauges.tick(unix) }
      const before = plan
      if (changed) newPlan(next, room, seconds)
      if (changed) { labels.tick(unix); gauges.tick(unix) }
      faces.refresh()
      if (plan === null) return false

      const relit = stage.lit.value !== lit || (state.pull === null) !== (pull === null) || state.pull?.over !== pull?.over, pulls = state.pull !== pull
      lit = stage.lit.value
      pull = state.pull
      // The day of a Keeper has the colour of its flame, which may be known later.
      const burning = plan.wall.panels ? plan.seats.map((s) => stage.candle(s.keeper)?.flame).join() : '', kindled = burning !== flames
      flames = burning
      if (changed || relit || kindled) paint(plan, next, relit || resized || moreFlows || before?.head.floor !== plan.head.floor)
      if (changed || relit || pulls) speak(plan, next)

      const pointed = pull === null && lit === null && state.at !== null ? slotAt(plan, state.at.x, state.at.y) : null
      if (pointed !== slot || changed) {
        slot = pointed
        veil(plan)
        labels.past(next, plan, slot)
        gauges.past(slot)
      }

      travels = still ? [] : travels.filter((t) => seconds - t.at < TRAVEL_LASTS)
      const busy = travels.length > 0 || pull !== null
      if (!still && !busy && !changed && !relit && now - shownAt < CALM_MS) return true
      shownAt = now
      if (shine !== null) motion.draw({ time: still ? STILL_AT : seconds + STILL_AT, plan, spills, keepers, shine, travels: travels.map((t) => ({ ...t, at: t.at + STILL_AT })), loose: looseLines(plan, next), past: slot !== null })
      return !still
    },
    box: (thing) => plan === null ? null : boxOf(plan, thing),
  }
}
