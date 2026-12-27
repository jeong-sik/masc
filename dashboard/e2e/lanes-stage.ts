/** Only the data and the effects are synthetic. Render the same look, host and font files as the dashboard. */
import { signal } from '@preact/signals-react'
import type { Candle } from '../src/flow-views/candle'
import { LOOKS, type LookId } from '../src/flow-views/catalogue'
import { NOW, sample } from '../src/flow-views/kit/scenes.test-fixture'
import type { Drawing, LookHand, Thing } from '../src/flow-views/look'
import { openStage } from '../src/flow-views/open-stage'
import { DAY_SLOTS } from '../src/flow-views/scene'

const wax = ['ivory', 'mint', 'lavender', 'rose', 'sky', 'butter'] as const
const colours = ['#ffdc91', '#60d6be', '#ae8aec', '#fa867f', '#78b9f3', '#f6af44']

// A small synthetic portrait. No production names, content or image files enter the probe.
async function face(i: number) {
  const canvas = document.createElement('canvas')
  canvas.width = canvas.height = 160
  const c = canvas.getContext('2d')!
  c.fillStyle = '#222039'
  c.fillRect(0, 0, 160, 160)
  c.fillStyle = colours[i % colours.length]!
  c.beginPath()
  c.roundRect(33, 53, 94, 104, 18)
  c.fill()
  c.fillStyle = '#ff8238'
  c.beginPath()
  c.moveTo(80, 2)
  c.bezierCurveTo(135, 70, 25, 70, 80, 2)
  c.fill()
  c.fillStyle = '#2b2027'
  for (const x of [60, 100]) {
    c.beginPath()
    c.ellipse(x, 92, 7, 11, 0, 0, 2 * Math.PI)
    c.fill()
  }
  c.beginPath()
  c.arc(80, 110, 11, 0, Math.PI)
  c.lineWidth = 4
  c.stroke()
  const img = new Image()
  img.src = canvas.toDataURL()
  await img.decode()
  return img
}

const lit = signal<Thing | null>(null)
const wall = signal(NOW)
const facts = signal(sample(59, 17))
const opening: Thing[] = []
const moves: unknown[] = []
const hand: LookHand = {
  opensAnswerForm: true,
  point: thing => { lit.value = thing }, open: thing => { opening.push(thing) },
  edits: {
    refusal: () => null,
    connect: (from, to) => moves.push({ from, to }), move: (from, end, to) => moves.push({ from, end, to }),
    switchFlow: (id, on) => moves.push({ id, on }),
  },
}
const errors: string[] = []
const frameTimes: number[] = []
const requests: boolean[] = []
let preparing = false
let drawing: Drawing | null = null
let end: AbortController | null = null
const settle = async () => {
  await document.fonts.ready
  await new Promise<void>(done => requestAnimationFrame(() => requestAnimationFrame(() => done())))
}
const globalStyles = document.adoptedStyleSheets.length
let editable: string[] = []
let answerable: string[] = []
window.addEventListener('pagehide', () => { end?.abort() }, { once: true })
const stage = document.getElementById('stage')!
async function show(id: LookId, count: number, routes: number, group = false, viewOnly = false, missing = false, still = true) {
  end?.abort()
  end = new AbortController()
  lit.value = null
  wall.value = NOW
  opening.length = moves.length = errors.length = frameTimes.length = requests.length = 0
  facts.value = sample(count, routes)
  if (missing) facts.value = { ...facts.peek(), flows: null }
  if (group) {
    const s = facts.peek()
    const name = s.keepers[0]!.name
    const end = { key: 'group:press', kind: 'group' as const, title: '편집부', keepers: [name] }
    facts.value = { ...s, keepers: s.keepers.map(k => k.name === name ? { ...k, group: 'press' } : k),
      groups: [{ id: 'press', name: end.title, members: end.keepers }],
      flows: s.flows!.map((f, i) => i > 0 ? f : { ...f,
        receivers: f.receivers.map(r => ({ ...r, end })), lines: f.lines.map(l => ({ ...l, to: end })) }) }
  }
  const { keepers } = facts.value
  const faces = await Promise.all(colours.map((_, i) => face(i)))
  const bodies = new Map<string, Candle>()
  for (const [i, k] of keepers.entries()) {
    bodies.set(k.name, {
      style: 'classic', wax: wax[i % wax.length]!, halfWidth: 0.3, halfHeight: 0.4, corner: 0.1, drips: [],
      flame: 'gold', flameSize: 1, flameLean: 0, twinFlame: false, horns: 'nub', hornColour: 'brass', hornLength: 1,
      eyes: 'bean', mouth: 'smile', blush: false, wears: null,
    })
  }
  const look = await LOOKS[id].load()
  // Reduced motion still allows a module to build in stages. Wait for its
  // first draw that requests no further build work, not a delay or a picture.
  let done!: () => void
  const built = new Promise<void>(resolve => { done = resolve })
  drawing = await openStage(stage, { ...look, mount(host) {
    editable = host.scene.peek().flows?.filter(f => f.canChange).map(f => f.id) ?? []
    answerable = host.scene.peek().asks?.filter(a => a.canAnswer).map(a => a.id) ?? []
    let requested = false
    const mounted = look.mount({ ...host, wake() { requested = true; host.wake() } })
    return { ...mounted, draw(frame) {
      requested = false
      const start = performance.now()
      const active = mounted.draw(frame)
      requests.push(active || requested)
      preparing = requested
      frameTimes.push(performance.now() - start)
      if (!requested) done()
      return active
    } }
  } }, {
    scene: facts, lit, still: signal(still), clock: wall, hand: viewOnly ? { point: hand.point, open: hand.open } : hand, signal: end.signal,
    faces: { loaded: signal(new Map(keepers.map((k, i) => [k.name, faces[i % faces.length]!]))), want() {} },
    candles: signal(bodies), onFail: error => {
      errors.push(error instanceof Error ? error.stack ?? error.message : String(error))
      done()
    },
  })
  await built
  await settle()
}
function measure() {
  const s = facts.peek()
  const boxes = [
    ...(s.asks ?? []).map(a => ({ kind: 'ask', id: a.id } as const)),
    ...(s.flows ?? []).map(f => ({ kind: 'flow', id: f.id } as const)),
    ...s.keepers.map(k => ({ kind: 'keeper', id: k.name } as const)),
  ].map(thing => ({ thing, box: drawing?.box(thing) ?? null }))
  return { boxes, errors, opening, moves, frameTimes, requests, pointed: lit.peek(), overflow: document.documentElement.scrollWidth - innerWidth,
    stage: [stage.clientWidth, stage.clientHeight], editable, answerable,
    originalAnswers: s.asks?.filter(a => a.canAnswer).map(a => a.id) ?? [],
    originalWritable: s.flows?.some(f => f.canChange), extraStyles: document.adoptedStyleSheets.length - globalStyles }
}
async function reveal(thing: Thing) {
  drawing?.reveal?.(thing)
  await settle()
  return drawing?.box(thing) ?? null
}
async function refreshAsk(partial: boolean) {
  const s = facts.peek()
  // Supply and withdraw the same permission on the same question while a
  // late delivery report for the second flow arrives. No stage reset.
  facts.value = { ...s,
    asks: s.asks?.map((a, i) => i ? a : { ...a, canAnswer: !partial, questionCount: partial ? 1 : 2,
      askedAt: partial ? null : NOW - 120 }) ?? null,
    flows: s.flows?.map((f, i) => {
      const delivered = i ? (partial ? null : 2) : 3
      const day = delivered === null ? null : Array.from({ length: DAY_SLOTS }, (_, j) => j === 0 ? delivered : 0)
      return { ...f, delivered, day }
    }) ?? null,
  }
  await settle()
}
async function rename(title: string, delivered?: number | null) {
  const before = requests.length
  const scene = facts.peek(), current = scene.flows?.[0]
  if (!current) throw new Error('expected at least one flow')
  const target = { kind: 'flow', id: current.id } as const
  facts.value = { ...scene, flows: scene.flows?.map(flow => flow.id !== current.id ? flow : {
    ...flow, name: title, delivered: delivered === undefined ? flow.delivered : delivered,
  }) ?? null }
  lit.value = target
  // On reduced motion the renderer explicitly requests any remaining build frames.
  // Follow those requests instead of assuming a given number of frames is enough.
  await document.fonts.ready
  const deadline = performance.now() + 15000
  do {
    await new Promise<void>(done => requestAnimationFrame(() => done()))
    if (performance.now() > deadline) throw new Error('Update did not complete')
  } while (!errors.length && (requests.length === before || preparing))
  return { target, box: drawing?.box(target) ?? null, errors, frames: requests.slice(before) }
}
async function undelivered(id: string | null) {
  const s = facts.peek()
  facts.value = { ...s, flows: s.flows?.map(f => ({...f, name:'편집부 소식', lost: id===f.id
    ? {at:NOW-60, what:'새 기사', why:'받는 곳이 닫혀 있습니다'} : null})) ?? null }
  await settle()
  return measure()
}
async function observation(active: boolean, unread: boolean) {
  const scene = facts.peek()
  facts.value = { ...scene, keepers: scene.keepers.map((k, i) => {
    const on = active && i === 0
    return { ...k, activity: on ? 'turning' : unread && i === 1 ? 'unobserved' : 'idle',
      turnStartedAt: on ? NOW - 1 : null, tail: null }
  }) }
  await settle()
}
async function advanceClock() {
  const before = frameTimes.length
  wall.value++
  await settle()
  return frameTimes.length - before
}
Object.assign(window, { probe: { ids: Object.keys(LOOKS), entries: Object.entries(LOOKS).map(([id,item]) => ({id, name:item.name})), show, measure, settle, reveal, refreshAsk, rename, undelivered, observation, advanceClock, slots: DAY_SLOTS } })
