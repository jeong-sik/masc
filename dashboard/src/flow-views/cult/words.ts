/** Every word of the hall, as elements that keep their places. */

import { el, keyed, put } from '../kit/elements'
import type { Lighting } from '../kit/lighting'
import { amount, fitLines, fitName, spanOf, tailStart, type Measure } from '../kit/words'
import type { Thing } from '../look'
import { runningCount } from '../../lib/keeper-activity'
import { activityCount, type FlowScene } from '../scene'
import { fontAt, NAME_SIZES, NAME_SPACE, type Face } from './fonts'
import { wordsAt } from './letters'
import { hallHasTitles } from './moons'
import { boxOf, nameSizes, TAG, type Letter, type Plan, type Share, type Soul } from './plan'
import { reachesOf, runs } from './people'
import { eclipseOf } from './stone'
import { INK, mix, waxOf } from '../kit/candles/tints'
import { saysOff, waxFor } from './wax'

interface Line { readonly text: string; readonly size: number; readonly colour: string; readonly face: Face }

interface Word {
  readonly key: string
  readonly x: number
  readonly y: number
  /** What of the word stands at `x` and `y`. */
  readonly hold: 'top' | 'middle' | 'bottom' | 'left'
  readonly lines: readonly Line[]
  readonly look?: 'pill' | 'drop' | 'drop unread' | 'sign' | 'carved' | 'row' | 'row tag' | 'pill burns' | 'spaced'
  readonly ground?: string
  readonly lit: (light: Lighting) => boolean
}

/** How much of the width of a flame is bright enough for dark numbers. */
const IN_FLAME = 0.95
/** The foot of a letter needs this much for the count of its questions beside the time. */
const COUNTED_W = 218
const PLUM = '#a3818b', NAME = '#e9cfb0', HEAD = '#bb979b', SLEEP = '#d8bca6'
const always = () => true

type Caption = { readonly text: string; readonly x: number; readonly y: number; readonly refused: boolean }
export interface Words {
  readonly place: (scene: FlowScene, plan: Plan, unix: number) => void
  readonly shine: (light: Lighting) => void
  readonly spokenName: (scene: FlowScene, plan: Plan, lit: Thing | null) => Caption | null
  readonly say: (words: Caption | null) => void
}

export function wordsIn(layer: HTMLElement, measure: Measure): Words {
  const said = el('div', 'say'), letters = el('div', 'letters'), stage = el('div', 'words')
  const completeNames = new Set<string>()
  layer.append(stage, letters, said)
  said.hidden = true
  const words = keyed<Word>(stage, (w) => w.key, (w) => el('div', `w ${w.hold} ${w.look ?? ''}`), (w, element) => {
    element.className = `w ${w.hold} ${w.look ?? ''}${element.classList.contains('off') ? ' off' : ''}`
    element.style.left = `${Math.round(w.x * 2) / 2}px`
    element.style.top = `${Math.round(w.y * 2) / 2}px`
    element.style.background = w.ground ?? ''
    while (element.childElementCount > w.lines.length) element.lastElementChild?.remove()
    for (const [i, line] of w.lines.entries()) {
      let part = element.children[i]
      if (part === undefined) { part = el('span', ''); element.append(part) }
      put(part, line.text)
      if (part instanceof HTMLElement) {
        part.style.font = fontAt(line.face)(Math.round(line.size * 10) / 10)
        part.style.lineHeight = w.look === 'row' || w.look === 'row tag' || line.face === 'number' ? '1' : '1.12'
        part.style.color = line.colour
      }
    }
  })
  const open = keyed<Letter>(letters, (l) => l.ask.id, () => el('section', 'letter', el('h3', ''), el('p', ''), el('div', 'foot', el('b', ''), el('small', ''))), (letter, element) => {
    const { ask, x, y, w, h } = letter, from = wordsAt(letter), [title, text, foot] = [...element.children]
    if (!(title instanceof HTMLElement) || !(text instanceof HTMLElement)) return
    element.hidden = letter.folded
    if (letter.folded) return
    Object.assign(element.style, { left: `${x + from}px`, top: `${y + 9}px`, width: `${w - from - 24}px`, height: `${h - 24}px` })
    const name = fitName(ask.keeper, w - from - 26, { from: 17, to: 13 }, fontAt('name'), measure)
    title.style.fontSize = `${name.size}px`
    put(title, name.head + name.tail)
    // As large as the sheet lets it be.
    const room = w - from - 26, high = h - 24 - 19 - 34, needs = (size: number) => Math.ceil(measure(ask.text, fontAt('korean')(size)) / room * 1.08)
    const size = [25, 22.5, 20, 18.5, 17, 16, 15, 14].find((s) => needs(s) * s * 1.2 <= high - (s > 17 ? 7 : 0)) ?? 14
    text.style.fontSize = `${size}px`
    text.style.setProperty('-webkit-line-clamp', String(Math.max(1, Math.floor(high / (size * 1.2)))))
    put(text, ask.text)
    put(foot?.querySelector('b') ?? null, ask.canAnswer ? '답하기' : '읽기')
  })
  const tickLetter = (letter: Letter, unix: number) => {
    const { ask, w } = letter, span = ask.askedAt === null ? null : spanOf(unix - ask.askedAt), counts = ask.questionCount > 1 && w - wordsAt(letter) - 24 >= COUNTED_W
    return [counts ? `질문 ${ask.questionCount}개` : null, span === null ? null : `${span.n}${span.unit} 지남`].filter((part) => part !== null).join(' · ')
  }

  let shown: Lighting | null = null
  const shine = (light: Lighting) => {
    shown = light
    words.each((w, element) => { element.classList.toggle('off', !w.lit(light)) })
    open.each((letter, element) => { element.classList.toggle('off', !light.ask(letter.ask)) })
  }
  return {
    place(scene, plan, unix) {
      completeNames.clear()
      words.sync([...moonWords(plan), ...soulWords(scene, plan, unix, measure, completeNames), ...hallWords(scene, plan, measure)])
      open.sync(plan.letters)
      open.each((letter, element) => { put(element.querySelector('small'), tickLetter(letter, unix)) })
      if (shown !== null) shine(shown)
    },
    shine,
    spokenName: (scene, plan, lit) => spokenName(scene, plan, lit, measure, completeNames),
    say(next) {
      said.hidden = next === null
      if (next === null) return
      put(said, next.text)
      said.classList.toggle('no', next.refused)
      said.style.left = `${next.x}px`
      said.style.top = `${next.y}px`
    },
  }
}

function moonWords(plan: Plan): Word[] {
  const { lines } = plan.hall
  const titles = !hallHasTitles(plan.hall) ? [] : plan.hall.vault.arches.flatMap((a): Word[] => a.title === null ? [] : [{
    key: `arch ${a.flows[0]}`, x: (a.x0 + a.x1) / 2, y: lines.band + 2, hold: 'top', look: 'carved', lit: (light) => a.flows.some((id) => light.flow(id)),
    lines: [{ text: a.title, size: 21, face: 'name', colour: mix(waxOf(plan.moons.find((m) => m.flow.id === a.flows[0])?.flow.tint ?? 0).light, '#c9a8d8', 0.45) }],
  }])
  return [...titles, ...plan.moons.flatMap((moon): Word[] => {
    const { flow, x, name, number, source, r } = moon, wax = waxFor(flow.tint, flow.on, 1), lit = (light: Lighting) => light.flow(flow.id), found: Word[] = []
    if (!flow.on) { if (saysOff(moon)) found.push({ key: `n ${flow.id}`, x, y: number?.y ?? moon.y, hold: 'middle', lines: [{ text: '꺼짐', size: Math.max(12, Math.min(34, r * 0.46)), face: 'small', colour: INK }], lit }) }
    else if (number !== null) found.push({ key: `n ${flow.id}`, x, y: number.y, hold: 'middle', lines: [{ text: number.text, size: number.size, face: 'number', colour: INK }], lit })
    else if (moon.unknown && moon.as !== 'listed') found.push({ key: `n ${flow.id}`, x, y: moon.y, hold: 'middle', lines: [{ text: '모름', size: Math.max(12, Math.min(20, r * 0.5)), face: 'small', colour: INK }], lit: r < 14 ? () => false : lit })
    if (source !== null) found.push({ key: `s ${flow.id}`, x, y: source.y, hold: 'middle', lines: [{ text: source.text, size: source.size, face: 'small', colour: mix(wax.deep, INK, 0.42) }], lit })
    if (name !== null) {
      const quiet = flow.delivered === 0, colour = name.inside ? INK : quiet || !flow.on ? '#b893a4' : mix(wax.light, wax.main, 0.3)
      found.push({ key: `m ${flow.id}`, x: name.x, y: name.top, hold: name.align === 'left' ? 'left' : 'top', look: name.inside ? undefined : 'carved', lines: name.lines.map((text) => ({ text, size: name.size, face: name.inside || r >= 38 ? 'korean' : 'small', colour })), lit })
    }
    return found
  })]
}

const fitted = (text: string, size: number, room: number, measure: Measure): number => Math.max(12, Math.min(size, size * room / measure(text, fontAt('number')(size))))

/** A Keeper name in two or three lines: what it shares with others of its family is small and dim. */
function nameLines(name: string, room: number, sizes: { readonly head: number; readonly tail: number }, colours: readonly [string, string], measure: Measure, most: 1 | 2 = 1) {
  const at = tailStart(name), font = fontAt('name'), tail = fitLines(name.slice(at), room, { from: sizes.tail, to: 12 }, 1, font, measure)
  const last: Line = { text: tail.lines[0] ?? '', size: tail.size, face: 'name', colour: colours[1] }
  if (at === 0) return { lines: [last], clipped: tail.clipped }
  const whole = name.slice(0, at), size = Math.max(12, Math.min(sizes.head, sizes.head * room / measure(whole, font(sizes.head)))), fits = (text: string) => measure(text, font(size)) <= room
  // It breaks where its own parts end, or not at all.
  const breaks = most === 1 || fits(whole) ? [] : [...whole.slice(0, -1).matchAll(/[-_.]/g)].map(({ index }) => index + 1).filter((end) => fits(whole.slice(0, end))), end = breaks.at(-1)
  const parts = end === undefined ? [whole] : [whole.slice(0, end), whole.slice(end)]
  const head = parts.map(part => fitLines(part, room, { from: size, to: size }, 1, font, measure))
  const lines = head.map((part): Line => ({ text: part.lines[0] ?? '', size, face: 'name', colour: colours[0] }))
  return { lines: [...lines, last], clipped: tail.clipped || head.some(part => part.clipped) }
}

/** How long the turn runs: in the flame when it is large enough, and else above it. */
function timeOf(soul: Soul, unix: number, measure: Measure): { readonly inside: boolean; readonly lines: readonly Line[] } | null {
  const { turnStartedAt } = soul.keeper
  if (turnStartedAt === null || soul.flame === null) return null
  const { n, unit } = spanOf(unix - turnStartedAt), { full, w } = soul.flame, large = Math.max(16, Math.min(soul.k * (0.12 + 0.13 * full), 60)), unitOf = (size: number) => Math.max(13, size * 0.56)
  const inside = (full > 0.4 || soul.wide) && measure(String(n), fontAt('number')(large)) + measure(unit, fontAt('small')(unitOf(large))) <= w * IN_FLAME
  const size = inside ? large : 17, colour = inside ? INK : '#f3cf9c'
  return { inside, lines: [{ text: String(n), size, face: 'number', colour }, { text: unit, size: unitOf(size), face: 'small', colour }] }
}

function soulWords(scene: FlowScene, plan: Plan, unix: number, measure: Measure, completeNames: Set<string>): Word[] {
  const { lines, crypt } = plan.hall, asking = new Set(scene.asks?.map((a) => a.keeper)), brought = new Map<string, { n: number; tint: number; most: number }>()
  for (const { flow, as } of plan.moons) if (as === 'vault') for (const reach of reachesOf(flow)) {
    if (!runs(reach) || reach.n === null) continue
    const was = brought.get(reach.keeper), n = reach.n
    brought.set(reach.keeper, was === undefined || n > was.most ? { n: (was?.n ?? 0) + n, tint: flow.tint, most: n } : { ...was, n: was.n + n })
  }
  return plan.souls.flatMap((soul): Word[] => {
    const { name, seat, keeper, flame, wide, cloth } = soul, lit = (light: Lighting) => light.keeper(name), { x } = seat, found: Word[] = []
    const time = timeOf(soul, unix, measure), sleeps = keeper.activity !== 'turning'
    if (seat.place === 'floor') {
      const fittedName = nameLines(name, seat.w - 4, nameSizes(seat, wide, lines.s), [HEAD, sleeps ? SLEEP : NAME], measure, lines.face - lines.lip - (cloth === null ? 0 : cloth.h + 24) > 64 ? 2 : 1)
      if (!fittedName.clipped) completeNames.add(name)
      found.push({ key: `k ${name}`, x, y: lines.face, hold: 'bottom', look: 'carved', lines: fittedName.lines, lit })
      if (time !== null && flame !== null) {
        const { inside } = time
        found.push({ key: `t ${name}`, x: inside ? x + 1 : x, y: inside ? soul.top - Math.max(flame.h * 0.33, 13) : soul.top - flame.h - 9, hold: 'middle', look: inside ? 'row' : 'row tag', lines: time.lines, lit })
      }
      if (keeper.backlog === null) found.push({ key: `q ${name}`, x, y: lines.lip + 17, hold: 'middle', look: 'carved', lines: [{ text: '모름', size: 13, face: 'small', colour: PLUM }], lit })
      if (cloth !== null) {
        // Dark on a cloth of one light wax, and bone with an edge over a seam between two.
        const parts = cloth.shares.map((share) => share.count / Math.max(1, keeper.backlog ?? 1)), filled = parts.length === 1 && (parts[0] ?? 0) > 0.8, y = lines.lip + cloth.h * (wide ? 0.5 : 0.47) + (cloth.said ? 10 : cloth.shares.length > 0 && !wide ? TAG * 0.6 : 1)
        found.push({ key: `q ${name}`, x, y, hold: 'middle', lines: [{ text: cloth.number, size: cloth.size, face: 'number', colour: filled ? INK : '#fff0d2' }], look: !filled && parts.some((part) => part > 0.05) ? 'carved' : undefined, lit })
        const share = [...cloth.shares].sort((a, b) => b.count - a.count)[0]
        if (cloth.said) found.push({ key: `w ${name}`, x: x - (share?.side ?? -1) * (cloth.w / 2 - 24), y: lines.lip + 17, hold: 'middle', lines: [{ text: '대기', size: 14, face: 'small', colour: '#fff6e4' }], lit })
        if (share !== undefined) found.push(pill(soul, share, lines.lip, unix, measure))
      }
    } else {
      const gallery = seat.place === 'gallery'
      if (gallery || crypt?.names === true) {
        const got = brought.get(name), tone: readonly [string, string] = [HEAD, sleeps ? (gallery ? '#dcc0a6' : '#cbae9e') : '#ffd9a0']
        const { lines: text, clipped } = nameLines(name, seat.w - NAME_SPACE, NAME_SIZES[seat.place], tone, measure, gallery ? 2 : 1)
        const replacesHead = time !== null && !gallery && text.length >= 2
        if (!clipped && !replacesHead) completeNames.add(name)
        if (time !== null) {
          const line: Line = { text: time.lines.map((part) => part.text).join(''), size: 13, face: 'small', colour: '#ffb45a' }
          if (replacesHead) text[0] = line
          else text.push(line)
        }
        else if (gallery && got !== undefined && got.n >= 1) text.push({ text: amount(Math.round(got.n)), size: fitted(amount(Math.round(got.n)), Math.max(17, Math.min(32, 9 + got.n ** 0.465)), seat.w - 4, measure), face: 'number', colour: waxOf(got.tint).light })
        found.push({ key: `k ${name}`, x, y: gallery ? seat.y + 14 : seat.y + 5, hold: 'top', look: 'carved', lines: text, lit })
      }
      const { backlog } = keeper
      if (backlog !== 0) found.push({ key: `q ${name}`, x: x + Math.min(soul.half + 5, seat.w / 2 - 6), y: soul.top + 4, hold: 'middle', look: backlog === null ? 'drop unread' : 'drop', lines: [{ text: backlog === null ? '–' : String(backlog), size: backlog !== null && backlog > 99 ? 12 : 15, face: 'number', colour: backlog === null ? HEAD : '#fff0d2' }], lit })
    }
    if (asking.has(name)) found.push({ key: `? ${name}`, x: x + Math.min(soul.half + 6, seat.w / 2 - 4), y: soul.top + (seat.place === 'floor' ? 2 : (keeper.backlog ?? 0) > 0 ? 27 : 0), hold: 'middle', look: 'sign', lines: [{ text: '?', size: seat.place === 'floor' ? 22 : 15, face: 'number', colour: INK }], lit })
    return found
  })
}

/** How much of the work a flow left there, and since when nobody came for it, or that it burns now. It hangs where the wax comes down. */
function pill(soul: Soul, { flow, tint, count, oldestAt, taken, side }: Share, lip: number, unix: number, measure: Measure): Word {
  const span = oldestAt === null || taken ? null : spanOf(unix - oldestAt), old = span !== null && oldestAt !== null && unix - oldestAt >= 3600, from = soul.wide ? (old ? 18 : 15) : old ? 14.5 : 13
  const texts = [...(taken ? [`${count}건 작업 중`] : span === null ? [] : [`${count}건 ${span.n}${span.unit}`]), `${count}건`], font = fontAt('korean'), room = soul.seat.w - 2, padded = (text: string, size: number) => measure(text, font(size)) + size * (taken ? 2 : 1.1)
  const fits = texts.find((text) => padded(text, from) <= room) ?? texts.at(-1) ?? '', size = Math.max(12, Math.min(from, from * room / padded(fits, from))), w = padded(fits, size)
  return { key: `p ${soul.name}`, x: soul.seat.x + side * (soul.seat.w / 2 - w / 2 - 1), y: lip - 7, hold: 'middle', look: taken ? 'pill burns' : 'pill', ground: waxOf(tint).main, lines: [{ text: fits, size, face: 'korean', colour: INK }], lit: (light) => light.keeper(soul.name) && light.line(flow, [soul.name]) }
}

function hallWords(scene: FlowScene, plan: Plan, measure: Measure): Word[] {
  const { width, height, hall } = plan, { s } = hall.lines, count = scene.keepers.length
  const { running: turning, unread: unseen, kind } = activityCount(scene.keepers)
  const half = 74 * Math.max(0.86, s), x = width - 16 - half, found: Word[] = []
  // Where nobody works and somebody was not seen, nobody knows.
  if (kind === 'unknown') found.push({ key: 'of', x, y: 16, hold: 'top', look: 'spaced', lit: always, lines: [`${count}명이`, '일하는지', '모릅니다'].map((text) => ({ text, size: Math.max(18, 25 * s), face: 'korean', colour: '#e6bf90' })) })
  else if (count > 0) {
    const text = runningCount(turning, unseen, amount)
    const big = fitted(text, Math.min(112 * s, 116), half * 2, measure)
    found.push({ key: 'working', x, y: 6, hold: 'top', lit: always, lines: [{ text, size: big, face: 'number', colour: '#ffd25a' }] })
    found.push({ key: 'of', x, y: 8 + big, hold: 'top', look: 'spaced', lit: always, lines: [
      { text: `${count}명 가운데 일합니다`, size: Math.max(14, 17.5 * s), face: 'korean', colour: '#e6bf90' },
      ...(scene.diskPct !== null && scene.diskPct >= 85 ? [{ text: `디스크 ${scene.diskPct}%`, size: 14, face: 'small' as const, colour: '#ff8c92' }] : unseen > 0 ? [{ text: `${unseen}명은 모릅니다`, size: 14, face: 'small' as const, colour: HEAD }] : []),
    ] })
  }
  if (hall.crypt !== null && hall.crypt.seats.some((seat) => seat.sleeper !== null)) {
    const asleep = scene.keepers.filter((k) => k.activity === 'idle' || k.activity === 'resting').length
    if (asleep > 0) found.push({ key: 'asleep', x: 38, y: (hall.crypt.top + height) / 2 + 2, hold: 'middle', lit: always, lines: [{ text: String(asleep), size: asleep > 99 ? 32 : 42, face: 'number', colour: '#c08c92' }, { text: '쉽니다', size: 14, face: 'small', colour: PLUM }] })
  }
  const wall = count === 0 ? 'Keeper가 없습니다' : scene.flows?.length === 0 ? '흐름이 없습니다' : null
  if (wall !== null) found.push({ key: 'wall', x: width / 2, y: eclipseOf(plan).y, hold: 'middle', lit: always, lines: [{ text: wall, size: Math.round(eclipseOf(plan).r * 0.17), face: 'korean', colour: '#ffd9a8' }] })
  if (plan.more !== null) {
    const { x: left, y, w, h, asks } = plan.more, piled = scene.asks?.filter((ask) => asks.includes(ask.id)) ?? []
    found.push({ key: 'more', x: left + w / 2, y: y + h / 2, hold: 'middle', lit: (light) => piled.some(light.ask), lines: [{ text: `+${asks.length}`, size: 20, face: 'number', colour: INK }] })
  }
  return found
}

/** The whole name of a lit thing that shows none, or only a part of it, where it stands. */
function spokenName(scene: FlowScene, plan: Plan, lit: Thing | null, measure: Measure, completeNames: ReadonlySet<string>): Caption | null {
  let text: string | null = null
  if (lit?.kind === 'flow') {
    const moon = plan.moons.find((m) => m.flow.id === lit.id)
    if (moon !== undefined && (moon.name === null || moon.name.clipped)) text = moon.flow.name
  } else if (lit?.kind === 'keeper') {
    if (!completeNames.has(lit.id)) text = lit.id
  } else if (lit?.kind === 'ask') text = scene.asks?.find((ask) => ask.id === lit.id && !plan.letters.some((l) => l.ask.id === ask.id && !l.folded))?.keeper ?? null
  const box = lit === null || text === null ? null : boxOf(plan, lit)
  if (box === null || text === null) return null
  const w = measure(text, fontAt('name')(17)) + 34, low = box.y + box.height + 40 > plan.height
  return { text, x: Math.max(8, Math.min(plan.width - w - 8, box.x + box.width / 2 - w / 2)), y: low ? box.y - 42 : box.y + box.height + 8, refused: false }
}
