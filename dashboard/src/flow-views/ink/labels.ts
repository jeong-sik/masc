/** Words stay words: set over the painting, so that they are sharp and can be read at any size. */

import { at, el, keyed, put } from '../kit/elements'
import type { Lighting } from '../kit/lighting'
import { amount } from '../kit/words'
import { DAY_SLOTS, directKeeper, HALF_HOUR_SEC, type FlowScene, type SceneAsk } from '../scene'
import { FONT } from './faces'
import { textColour } from './inks'
import { span, timeAt, type Mark } from './marks'
import { LABEL_GAP } from './names'
import type { Plan } from './plan'
import type { Scroll } from './scrolls'
import type { Stand } from './shore'
import type { Stone } from './streams'
import type { Title } from './titles'

/** Size of the hand a question is written in. */
const LETTER = 28
/** From here on a turn is long, and its time is written large. */
const LONG_TURN = 1200
const FULL_DISK = 90

export interface Labels {
  readonly place: (scene: FlowScene, plan: Plan) => void
  readonly tick: (unix: number) => void
  readonly shine: (l: Lighting) => void
  readonly say: (words: { readonly text: string; readonly x: number; readonly y: number; readonly refused: boolean } | null) => void
  readonly askHeight: (ask: SceneAsk, width: number) => number
}

export function labelsIn(layer: HTMLElement): Labels {
  let plan: Plan | null = null, unix = 0
  let given: ReadonlyMap<string, { readonly n: number; readonly tint: number }> = new Map()
  const css = (element: HTMLElement, name: string, value: string) => { if (element.style.getPropertyValue(name) !== value) element.style.setProperty(name, value) }

  const ruler = el('p', 'asks ruler')
  layer.append(ruler)
  const letter = FONT.letter(LETTER)
  ruler.style.font = letter
  const asks = keyed<Scroll>(layer, (s) => s.ask.id, () => { const text = el('p', 'asks'), who = el('small', ''); text.style.font = letter; who.style.font = FONT.pen(14); return el('div', 'scroll', text, who) }, (s, element) => {
    at(element, s.area.x, 0)
    css(element, 'width', `${s.area.w}px`)
    css(element, 'height', `${s.area.h + s.area.y}px`)
    element.classList.toggle('rolled', !s.open)
    put(element.querySelector('p'), s.open ? s.ask.text : '')
    put(element.querySelector('small'), s.open ? `${s.ask.keeper}${s.ask.questionCount > 1 ? ` · 질문 ${s.ask.questionCount}개` : ''}` : '')
  })
  const names = keyed<Stand>(layer, (s) => s.keeper.name, () => el('div', 'who', el('i', ''), el('b', ''), el('em', '')), (s, element) => {
    const name = plan?.names.get(s.keeper.name), [head, own, brought] = [...element.children]
    if (name === undefined || !(head instanceof HTMLElement) || !(own instanceof HTMLElement) || !(brought instanceof HTMLElement)) return
    at(element, s.lot.x, s.lot.foot + LABEL_GAP)
    css(head, 'font', name.head === null ? '' : FONT.pen(name.head.size))
    put(head, name.head === null ? '' : name.head.head + name.head.tail)
    css(own, 'font', FONT.pen(name.own.size))
    put(own, name.own.head + name.own.tail)
    const { backlog } = s.keeper, day = s.lot.row === 'bank' && backlog === 0 ? given.get(s.keeper.name) : undefined
    put(brought, day !== undefined ? amount(day.n) : backlog === null ? '모름' : '')
    css(brought, 'font', FONT.pen(day === undefined ? 13 : 17))
    css(brought, 'color', day === undefined ? 'var(--pale)' : textColour(day.tint))
    element.classList.toggle('rest', s.lot.row === 'bank')
  })
  const turns = keyed<Stand>(layer, (s) => s.keeper.name, () => el('div', 'turn'), () => {})
  const lefts = keyed<Mark>(layer, (m) => m.key, () => el('div', 'left', el('b', ''), el('b', '')), (m, element) => {
    at(element, m.area.x + (m.end ? m.area.w : 0), m.area.y)
    element.classList.toggle('before', m.end)
    css(element, 'color', m.red ? 'var(--red)' : textColour(m.stream.tint))
    css(element, 'font', FONT.pen(m.size))
  })
  const titles = keyed<Title>(layer, (t) => t.peak.flow.id, () => el('div', 'title'), (t, element) => {
    at(element, t.area.x, t.area.y)
    css(element, 'font', FONT.pen(t.size))
    const said = t.lines.join('\n')
    if (element.textContent !== said) element.textContent = said
  })
  const stones = keyed<Stone>(layer, (s) => s.flow.id, () => el('div', 'stone'), (s, element) => { at(element, s.x + 24, s.y - 5); css(element, 'font', FONT.pen(13)); put(element, s.name ?? '') })
  const works = el('div', 'works', '명이 일합니다'), day = el('div', 'day'), empty = el('div', 'empty'), words = el('div', 'words')
  layer.append(works, day, empty, words)

  function tick(now: number): void {
    unix = now
    if (plan === null) return
    const { candle } = plan
    turns.each((s, element) => {
      const { turnStartedAt } = s.keeper, seconds = turnStartedAt === null ? null : unix - turnStartedAt, long = seconds !== null && seconds >= LONG_TURN, size = long ? 27 * Math.min(1, 0.55 + s.lot.u * 0.3) : 14
      put(element, seconds === null ? '' : span(seconds))
      css(element, 'font', (long ? FONT.brush : FONT.pen)(size))
      at(element, s.lot.x, Math.max(2, timeAt(s, unix, candle) - size))
    })
    lefts.each(({ says }, element) => { const lines = says(unix); for (const [i, line] of [...element.children].entries()) put(line, lines[i] ?? '') })
  }

  return {
    tick,
    askHeight(ask, width) {
      ruler.style.width = `${width}px`
      put(ruler, ask.text)
      return ruler.offsetHeight
    },
    place(scene, next) {
      plan = next
      const { room } = next, best = new Map<string, { n: number; tint: number }>()
      for (const flow of scene.flows ?? []) for (const { end, delivered } of flow.receivers) {
        const only = directKeeper(end)
        if (only === undefined || delivered === null || delivered === 0) continue
        const was = best.get(only)
        if (was === undefined || delivered > was.n) best.set(only, { n: delivered, tint: flow.tint })
      }
      given = best
      const stands = [...next.stands.values()]
      asks.sync(next.scrolls)
      names.sync(stands.filter((s) => s.lot.row !== 'boat'))
      turns.sync(stands.filter((s) => s.lot.row !== 'boat' && s.keeper.activity === 'turning'))
      lefts.sync(next.marks)
      titles.sync(next.titles.filter((t) => !t.inked))
      stones.sync(next.stones.filter((s) => s.name !== null))
      const { head } = next
      works.hidden = next.empty
      at(works, head.area.x + 4, head.area.y + head.size * 1.08)
      css(works, 'font', FONT.brush(Math.max(22, head.size * 0.5)))
      const date = new Date((scene.dayStartsAt + DAY_SLOTS * HALF_HOUR_SEC) * 1000), full = scene.diskPct !== null && scene.diskPct >= FULL_DISK
      put(day, `${date.getMonth() + 1}월 ${date.getDate()}일 · 하루 동안 전달${scene.diskPct === null ? '' : ` · 디스크 ${scene.diskPct}%`}`)
      day.classList.toggle('full', full)
      css(day, 'font', FONT.pen(13))
      put(empty, scene.flows === null ? '' : scene.keepers.length === 0 ? 'Keeper가 없습니다' : scene.flows.length === 0 ? '흐름이 없습니다' : '')
      css(empty, 'font', FONT.brush(44))
      at(empty, room.w * 0.5, scene.keepers.length === 0 ? room.h * 0.86 : room.foot * 0.55)
    },
    shine(l) {
      const dim = (element: HTMLElement, lit: boolean) => { element.classList.toggle('off', !lit) }
      names.each((s, element) => { dim(element, l.keeper(s.keeper.name)); element.classList.toggle('near', l.near === s.keeper.name) })
      turns.each((s, element) => dim(element, l.keeper(s.keeper.name)))
      lefts.each(({ stream }, element) => dim(element, l.line(stream.flow, stream.keepers)))
      titles.each((t, element) => dim(element, l.flow(t.peak.flow.id)))
      stones.each((s, element) => dim(element, l.flow(s.flow.id)))
      asks.each((s, element) => dim(element, l.whole || l.ask(s.ask)))
      for (const one of [works, day]) dim(one, l.whole)
    },
    say(said) {
      words.hidden = said === null
      if (said === null) return
      put(words, said.text)
      words.classList.toggle('refused', said.refused)
      css(words, 'font', FONT.pen(17))
      const w = words.offsetWidth, most = (plan?.room.w ?? w) - w - 6
      at(words, Math.max(6, Math.min(most, said.x)), Math.max(4, said.y))
    },
  }
}
