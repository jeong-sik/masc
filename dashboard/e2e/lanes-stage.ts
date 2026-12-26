/** Only the data and the effects are synthetic. Render the same look, host and font files as the dashboard. */
import { signal } from '@preact/signals-react'
import { installViewportListener, isMobileViewport, screenShortSide, viewportHeight, viewportWidth } from '../src/shell/shell-state'
import type { Candle } from '../src/workspaces/lanes/looks/candle'
import { LOOKS, type LookId } from '../src/workspaces/lanes/looks/catalogue'
import { flow, keeper, NOW, scene } from '../src/workspaces/lanes/looks/kit/scenes.test-fixture'
import type { Drawing, LookHand, Thing } from '../src/workspaces/lanes/looks/look'
import { openStage } from '../src/workspaces/lanes/looks/open-stage'
import { DAY_SLOTS, FLOW_TINTS, HALF_HOUR_SEC, type LanesScene } from '../src/workspaces/lanes/looks/scene'

const desks = ['morning', 'valley', 'quiet', 'blue', 'silver', 'paper', 'spring', 'velvet', 'night', 'snow']
const roles = ['editor', 'reader', 'maker', 'printer', 'weaver', 'painter', 'listener', 'carver']
const topics = ['아침 소식', '문서 검토 요청', '새 원고 편집', '디자인 확인', '사진과 기록', '변경 내역', '독자 편지', '오늘의 주문', '프로젝트 알림']
const wax = ['ivory', 'mint', 'lavender', 'rose', 'sky', 'butter'] as const
const colours = ['#ffdc91', '#60d6be', '#ae8aec', '#fa867f', '#78b9f3', '#f6af44']

function sample(count: number, routes: number): LanesScene {
  const people = Array.from({ length: count }, (_, i) => keeper(
    desks[i % desks.length] + '-' + roles[Math.floor(i / desks.length) % roles.length] + (i >= desks.length * roles.length ? '-' + i : ''),
    {
      activity: i % 4 === 0 ? 'turning' : 'idle',
      turnStartedAt: i % 4 === 0 ? NOW - 53 * (i + 1) : null,
      backlog: i === 2 ? null : i % 3 === 0 ? Math.max(0, 35 - i) : 0,
      tail: i % 4 === 0 ? '두 원고를 대조하고 제목을 다시 살피고 있어요.' : null,
      contextPct: i === 0 ? 78 : null,
    },
  ))
  const flows = Array.from({ length: routes }, (_, i) => {
    const entries = people.slice(i * 3, i * 3 + (i % 4) + 1)
    const day = Array.from({ length: DAY_SLOTS }, (_, j) =>
      (j * 7 + i) % 5 === 0 ? 0 : Math.floor((1 + (i * 3 + j) % 9) * routes / (i + 1)))
    const total = day.reduce((a, b) => a + b, 0)
    const reach = entries.map(({ name }, j) => [name, Math.floor(total / entries.length) + Number(j < total % entries.length)] as const)
    return {
      ...flow('flow-' + i, i % FLOW_TINTS, reach),
      name: topics[i % topics.length] + (i >= topics.length ? ' ' + (i + 1) : ''),
      day: i === 4 ? null : day, delivered: i === 4 ? null : total, on: i !== 5,
      canChange: i !== 3, owner: i === 3 ? 'other' as const : 'shared' as const,
    }
  })
  return scene(people, flows, {
    dayStartsAt: (Math.floor(NOW / HALF_HOUR_SEC) - DAY_SLOTS + 1) * HALF_HOUR_SEC,
    diskPct: 62,
    asks: people.slice(0, 2).map((k, i) => ({
      id: 'ask-' + i, keeper: k.name, askedAt: NOW - (2 - i) * 480, questionCount: 1, canAnswer: true,
      text: i === 0 ? '오늘의 첫 소식을 독자에게 전할까요?' : '두 번째 사진은 어느 쪽으로 할까요?',
    })),
  })
}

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
const facts = signal(sample(59, 17))
const opening: Thing[] = []
const moves: unknown[] = []
const hand: LookHand = {
  point: thing => { lit.value = thing }, open: thing => { opening.push(thing) }, refusal: () => null,
  connect: (from, to) => moves.push({ from, to }), move: (from, end, to) => moves.push({ from, end, to }),
  switchFlow: (id, on) => moves.push({ id, on }),
}
const errors: string[] = []
let drawing: Drawing | null = null
let end: AbortController | null = null
const settle = async () => {
  await document.fonts.ready
  await new Promise<void>(done => requestAnimationFrame(() => requestAnimationFrame(() => done())))
}
const remove = installViewportListener()
window.addEventListener('pagehide', () => { end?.abort(); remove() }, { once: true })
const stage = document.getElementById('stage')!
async function show(id: LookId, count: number, routes: number) {
  end?.abort()
  end = new AbortController()
  lit.value = null
  opening.length = moves.length = errors.length = 0
  facts.value = sample(count, routes)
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
    let requested = false
    const mounted = look.mount({ ...host, wake() { requested = true; host.wake() } })
    return { ...mounted, draw(frame) {
      requested = false
      const active = mounted.draw(frame)
      if (!requested) done()
      return active
    } }
  } }, {
    scene: facts, lit, still: signal(true), clock: signal(NOW), hand, signal: end.signal,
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
  return { boxes, errors, opening, moves, overflow: document.documentElement.scrollWidth - innerWidth,
    stage: [stage.clientWidth, stage.clientHeight], viewport: [viewportWidth.peek(), viewportHeight.peek()],
    screen: [screen.width, screen.height], short: screenShortSide.peek(), mobile: isMobileViewport.peek() }
}
Object.assign(window, { probe: { ids: Object.keys(LOOKS), show, measure, settle } })
