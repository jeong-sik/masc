import { describe, expect, it } from 'vitest'
import { cableLanes, laneOffset, singleLane, type ShelfScroll } from './patchbay-cable-lanes'
import { computeCableGeometry, jackClearances, type SocketMeasurement } from './patchbay-cables-svg'
import type { PatchbayCable } from '../../patchbay/patchbay-model'
import { traceCablePulse, traceSignalFlow } from './patchbay-signal-flow'
import { makeUtilities } from '../../patchbay/patchbay-model.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('patchbay-signal-flow & catenary geometry', () => {
  it('traces multi-hop waves across utilities and terminates safely on feedback cycles', () => {
    const snap = makeFixtureSnapshot()
    const patch = snap.patches[0]!
    const wave = traceSignalFlow('group:builders.out.task_submitted', patch.cables, patch.utilities, {
      waveId: 7,
      gateContext: { groups: snap.groups },
    })

    expect(wave.waveId).toBe(7)
    expect(wave.hops.map((h) => [h.cableId, h.hopIndex])).toEqual([
      ['submit-to-gate', 0],
      ['gate-to-review', 1],
      ['reject-to-builders', 2],
    ])
    // Feedback cycle back into submit-to-gate is caught without looping infinitely.
    expect(wave.cycleEdgesDetected).toContain('submit-to-gate')
    expect(wave.hops[1]!.delayMs).toBeGreaterThan(wave.hops[0]!.delayMs)
  })

  it('does not carry a wave out through a jack nothing rings', () => {
    const snap = makeFixtureSnapshot()
    const patch = snap.patches[0]!
    const rejectJack = patch.cables.find((c) => c.id === 'reject-to-builders')!.fromJack
    const wave = traceSignalFlow('group:builders.out.task_submitted', patch.cables, patch.utilities, {
      gateContext: { groups: snap.groups },
      silentJacks: new Set([rejectJack]),
    })
    expect(wave.hops.map((h) => h.cableId)).toEqual(['submit-to-gate', 'gate-to-review'])
    expect(traceSignalFlow(rejectJack, patch.cables, patch.utilities, { silentJacks: new Set([rejectJack]) }).hops).toEqual([])
  })

  it('stops on a known closed gate and leaves a missing Goal undecided without a snapshot', () => {
    const line = makeFixtureSnapshot().patches[0]!.cables[0]!
    for (const [gate, stop] of [['false', 'closed'], ['goal_phase:release=executing', 'dynamic']] as const) {
      const wave = traceCablePulse(line.id, [{ ...line, gate }], [])
      expect(wave.hops[0]?.stop).toBe(stop)
      expect(wave.reachedJacks).not.toContain(line.toJack)
    }
  })

  it('halts propagation at a closed Gate VCA and marks blocked utilities', () => {
    const snap = makeFixtureSnapshot()
    const allBusyGroups = snap.groups.map((g) => ({
      ...g,
      members: g.members.map((m) => ({ ...m, status: 'BUSY' as const })),
    }))
    const patch = snap.patches[0]!
    const wave = traceSignalFlow('group:builders.out.task_submitted', patch.cables, patch.utilities, {
      gateContext: { groups: allBusyGroups },
    })
    expect(wave.hops.map((h) => h.cableId)).toEqual(['submit-to-gate'])
    expect(wave.stoppedUtilities.get('review-gate')).toBe('closed')
  })

  it('traces Switch fan-out branches and direct cable pulse', () => {
    const utils = makeUtilities()
    const cables: PatchbayCable[] = [
      { id: 'in', fromJack: 'domain:verifier.out.verdict_approved', toJack: 'utility:verdict-switch.in.trigger', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null },
      { id: 'b-ok', fromJack: 'utility:verdict-switch.out.branch:ok', toJack: 'utility:release-gate.in.trigger', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null },
      { id: 'b-fix', fromJack: 'utility:verdict-switch.out.branch:fix', toJack: 'keeper:fixer.in.inbox', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null },
      { id: 'j-out', fromJack: 'utility:release-gate.out.fire', toJack: 'keeper:lead.in.inbox', wake: 'CARRY', whenFilter: 'any', excludeActor: false, gate: null },
    ]
    const wave = traceCablePulse('in', cables, utils)
    expect(wave.hops.map((h) => [h.cableId, h.hopIndex])).toEqual([
      ['in', 0],
      ['b-ok', 1],
      ['b-fix', 1],
      ['j-out', 2],
    ])
  })

  it('clears the front sockets for a passing cable but preserves the cable plugged into them', () => {
    const top = { x: 110, y: 188 }
    const bottom = { x: 230, y: 344 }
    const sockets = new Map<string, SocketMeasurement>([
      ['source', { shelf: 'top', point: { x: 110, y: 120 } }],
      ['front-out', { shelf: 'top', point: top }],
      ['front-in', { shelf: 'bot', point: bottom }],
      ['target', { shelf: 'bot', point: { x: 230, y: 410 } }],
      ['next-bay', { shelf: 'bot', point: { x: 340, y: 344 } }],
    ])
    const gaps = jackClearances(sockets, [
      { id: 'passing', fromJack: 'source', toJack: 'target' },
      { id: 'plugged', fromJack: 'front-out', toJack: 'front-in' },
      { id: 'loop', fromJack: 'front-in', toJack: 'target' },
    ])
    expect(gaps.get('passing')).toEqual([top, bottom])
    expect(gaps.has('plugged')).toBe(false)
    expect(gaps.has('loop')).toBe(false)
  })

  it('gives each branch a separate hit area even with wrapped receivers and a return wire', () => {
    const sockets = new Map<string, SocketMeasurement>([
      ['out', { shelf: 'top', point: { x: 20, y: 50 } }],
    ])
    const cables = Array.from({ length: 8 }, (_, i) => {
      const id = 'branch-' + i
      sockets.set(id, { shelf: 'bot', point: { x: 420 + i * 50, y: 600 + i * 75 } })
      return i === 0 ? { id, fromJack: id, toJack: 'out' } : { id, fromJack: 'out', toJack: id }
    })
    const { byId, height } = cableLanes(sockets, cables, 'x')
    const corridor = { top: 200, bottom: 200 + height }
    const tracks = cables.map(({ id, fromJack, toJack }) => {
      const from = sockets.get(fromJack)!
      const to = sockets.get(toJack)!
      const route = (selected: boolean) => computeCableGeometry(
        from.point, to.point, from.shelf, to.shelf, byId.get(id)!, corridor, selected,
      )
      const wire = route(false)
      expect(route(true).mid).toEqual(wire.mid)
      expect(wire.isFeedback).toBe(from.shelf === 'bot')
      expect(wire.mid.y - 11).toBeGreaterThan(corridor.top)
      expect(wire.mid.y + 11).toBeLessThan(corridor.bottom)
      return wire.mid.y
    })
    for (let i = 1; i < tracks.length; i++) {
      // The nearer receiver turns below the next wire instead of crossing it.
      expect(tracks[i - 1]! - tracks[i]!).toBeGreaterThanOrEqual(14)
    }
    expect(cableLanes(sockets, [...cables].reverse(), 'x').byId).toEqual(byId)
  })

  it('keeps coincident and near-vertical wires apart with the arrow following the handoff', () => {
    const sockets = new Map<string, SocketMeasurement>()
    const cables = [100, 100, 100, 116, 120].map((x, i) => {
      const id = 'wire-' + i
      const top = 'out-' + i
      const bot = 'in-' + i
      sockets.set(top, { shelf: 'top', point: { x, y: 20 } })
      sockets.set(bot, { shelf: 'bot', point: { x: i === 4 ? x + 10 : x, y: 220 + i * 40 } })
      return i === 1 ? { id, fromJack: bot, toJack: top } : { id, fromJack: top, toJack: bot }
    })
    const { byId } = cableLanes(sockets, cables, 'x', 140)
    const points = cables.map(({ id, fromJack, toJack }) => {
      const from = sockets.get(fromJack)!
      const to = sockets.get(toJack)!
      const { mid, arrow, toMid } = computeCableGeometry(
        from.point, to.point, from.shelf, to.shelf, byId.get(id)!, { top: 60, bottom: 180 }, false,
      )
      expect(arrow).toEqual({ ...mid, deg: from.shelf === 'top' ? 90 : -90 })
      const [x, y] = toMid.trim().split(/[\s,]+/u).slice(-2).map(Number)
      expect(Math.hypot(x! - mid.x, y! - mid.y)).toBeLessThan(0.08)
      expect(mid.x - 7).toBeGreaterThan(0)
      expect(mid.x + 7).toBeLessThan(140)
      return mid.x
    })
    for (let i = 1; i < points.length; i++) expect(points[i]! - points[i - 1]!).toBeGreaterThanOrEqual(14)
    expect(cableLanes(sockets, [...cables].reverse(), 'x', 140).byId).toEqual(byId)
  })

  it('keeps the pointer strokes separate and the shelf steady across its entire travel', () => {
    const at = (scrollLeft: number) => {
      const sockets = new Map<string, SocketMeasurement & { scroll?: ShelfScroll }>()
      const cables = Array.from({ length: 12 }, (_, i) => {
        const x = i * 160 + 50
        const fromJack = 'out-' + i
        const toJack = 'in-' + i
        sockets.set(fromJack, { shelf: 'top', point: { x, y: 20 } })
        sockets.set(toJack, { shelf: 'bot', scroll: { left: scrollLeft, max: 1800 }, point: { x: x + 10 - scrollLeft, y: 260 } })
        return { id: String(i), fromJack, toJack }
      })
      const { byId, height } = cableLanes(sockets, cables, 'x')
      const corridor = { top: 40, bottom: 40 + Math.max(82, height) }
      const rows = cables.map(({ id, fromJack, toJack }) => computeCableGeometry(
        sockets.get(fromJack)!.point, sockets.get(toJack)!.point, 'top', 'bot', byId.get(id)!, corridor, false,
      ).mid.y)
      return { height, rows }
    }
    const initial = at(0)
    const shifted = at(1800)
    expect(at(900).height).toBe(initial.height)
    expect(shifted.height).toBe(initial.height)
    expect(new Set(initial.rows).size).toBe(1)
    for (let i = 1; i < shifted.rows.length; i++) {
      expect(shifted.rows[i]! - shifted.rows[i - 1]!).toBeGreaterThanOrEqual(14)
    }
  })

  it('reuses room between disjoint runs and measures connected columns along the rows', () => {
    const sockets = new Map<string, SocketMeasurement>([
      ['a', { shelf: 'top', point: { x: 40, y: 50 } }],
      ['b', { shelf: 'bot', point: { x: 140, y: 480 } }],
      ['c', { shelf: 'top', point: { x: 180, y: 150 } }],
      ['d', { shelf: 'bot', point: { x: 320, y: 600 } }],
    ])
    const separate = [
      { id: 'left', fromJack: 'a', toJack: 'b' },
      { id: 'right', fromJack: 'c', toJack: 'd' },
    ]
    const bridge = { id: 'both', fromJack: 'a', toJack: 'd' }
    const connected = cableLanes(sockets, separate, 'y')
    const left = connected.byId.get('left')!
    const right = connected.byId.get('right')!
    expect(laneOffset(left, 40)).not.toBe(laneOffset(right, 40))
    const { byId, height } = cableLanes(sockets, [...separate, bridge], 'x')
    expect(height).toBe(connected.height)
    expect(byId.get('left')).toEqual(byId.get('right'))
    expect(byId.get('both')!.index).not.toBe(byId.get('left')!.index)
    sockets.delete('d')
    expect(cableLanes(sockets, [...separate, bridge], 'x').byId).toEqual(new Map([['left', singleLane]]))
  })

  it('keeps captions and stop marks clear of wrapped ports on either shelf', () => {
    const corridor = { top: 400, bottom: 482 }
    for (const [fromShelf, fromY, toShelf, toY] of [
      ['top', 50, 'top', 180],
      ['bot', 700, 'bot', 790],
      ['top', 50, 'bot', 510],
      ['bot', 820, 'top', 380],
    ] as const) {
      for (const selected of [false, true]) {
        const { mid, arrow, toMid } = computeCableGeometry(
          { x: 245, y: fromY }, { x: 35, y: toY }, fromShelf, toShelf, singleLane, corridor, selected,
        )
        expect(mid.y - 11).toBeGreaterThan(corridor.top)
        expect(mid.y + 11).toBeLessThan(corridor.bottom)
        // A stopped packet runs to the last coordinate of its motion
        // path. Compare that actual point to the pin after SVG rounding.
        const [x, y] = toMid.trim().split(/[\s,]+/u).slice(-2).map(Number)
        expect(Math.hypot(x! - mid.x, y! - mid.y)).toBeLessThan(0.08)
        expect(arrow.x).toBeLessThan(mid.x)
        expect(arrow.x).toBeGreaterThan(35)
      }
    }
  })

  it('routes the usual loops and handoffs with their direction and tension', () => {
    const corridor = { top: 240, bottom: 360 }

    const topRelaxed = computeCableGeometry({ x: 180, y: 232 }, { x: 520, y: 232 }, 'top', 'top', singleLane, corridor, false)
    const topLifted = computeCableGeometry({ x: 180, y: 232 }, { x: 520, y: 232 }, 'top', 'top', singleLane, corridor, true)
    expect(topRelaxed.isFeedback).toBe(false)
    expect(topRelaxed.mid.y).toBeGreaterThan(232)
    expect(topRelaxed.mid.y).toBeLessThan(corridor.bottom)
    expect(topLifted.mid.y).toBeLessThan(topRelaxed.mid.y)

    const botLoop = computeCableGeometry({ x: 640, y: 368 }, { x: 260, y: 368 }, 'bot', 'bot', singleLane, corridor, false)
    expect(botLoop.isFeedback).toBe(true)
    expect(botLoop.mid.y).toBeLessThan(368)
    expect(botLoop.mid.y).toBeGreaterThan(corridor.top)

    const topToBot = computeCableGeometry({ x: 300, y: 232 }, { x: 760, y: 368 }, 'top', 'bot', singleLane, corridor, false)
    expect(topToBot.isFeedback).toBe(false)
    expect(topToBot.mid.y).toBeGreaterThanOrEqual(232)
    expect(topToBot.mid.y).toBeLessThanOrEqual(368)

    const botToTop = computeCableGeometry({ x: 820, y: 368 }, { x: 460, y: 232 }, 'bot', 'top', singleLane, corridor, false)
    expect(botToTop.isFeedback).toBe(true)
    expect(botToTop.mid.y).toBeGreaterThanOrEqual(232)
    expect(botToTop.mid.y).toBeLessThanOrEqual(368)
    expect(botToTop.pathD).not.toContain('NaN')
  })
})
