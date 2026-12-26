/** The paper strip with the questions, and the bell that prints it. */

import { fitQuestion } from '../kit/question'
import { el, keyed, put } from '../kit/elements'
import type { Faces } from '../kit/faces'
import type { Lighting } from '../kit/lighting'
import { spanOf, type Measure } from '../kit/words'
import type { SceneAsk } from '../scene'
import { askedBy, type Paper, type Slip } from './paper'
import { drawn } from './type'

const BELL = '<svg viewBox="0 0 24 24" fill="currentColor"><path d="M12 2.2a1.6 1.6 0 0 0-1.6 1.6v.6A6.3 6.3 0 0 0 5.700 10.500v4.300l-1.900 2.700a.9.9 0 0 0 .75 1.400h14.900a.9.9 0 0 0 .75-1.400l-1.900-2.700v-4.300a6.300 6.300 0 0 0-4.700-6.100v-.6A1.600 1.600 0 0 0 12 2.200zM9.500 20.200a2.600 2.600 0 0 0 5 0z"/></svg>'

/** A folded slip narrower than this says only the number and its unit. */
const WITH_THE_LAST_LETTER = 54
const QUESTION_SIZES = [23, 21, 19, 17, 16, 15] as const

export interface Letters {
  readonly place: (paper: Paper, asks: readonly SceneAsk[] | null, unix: number) => void
  readonly shine: (light: Lighting) => void
  readonly tick: (unix: number) => void
}

export function lettersIn(layer: HTMLElement, faces: Faces, measure: Measure): Letters {
  const body = el('div', 'printer'), bell = el('span', 'bell'), count = el('b', 'many')
  bell.append(drawn(BELL))
  body.append(bell, count)
  const strip = el('div', 'strip'), rest = el('div', 'slip folded rest', el('b', ''))
  let piled: readonly string[] = [], asked: readonly SceneAsk[] = []
  layer.append(strip, rest)
  const slips = keyed<Slip>(layer, ({ ask }) => ask.id, () => el('div', 'slip'), (slip, paper, previous) => {
    const { ask, folded, face, x, y, w, h } = slip
    paper.style.cssText = `left:${x}px;top:${y}px;width:${w}px;height:${h}px`
    if (previous && previous.folded === folded && previous.face === face && previous.w === w && previous.h === h &&
      previous.ask.text === ask.text && previous.ask.keeper === ask.keeper && previous.ask.questionCount === ask.questionCount) return
    paper.classList.toggle('folded', folded)
    const picture = faces.make(ask.keeper, face), age = el('em', '')
    if (folded) { paper.replaceChildren(picture, age); return }
    const head = el('h2', '', el('b', '', ask.keeper), age)
    if (ask.questionCount > 1) head.append(el('i', '', `질문 ${ask.questionCount}개`))
    const text = el('p', '', ask.text)
    paper.replaceChildren(picture, el('div', 'words', head, text))
    fitQuestion(text, QUESTION_SIZES)
  })
  layer.append(body)

  let before: ReadonlySet<string> | null = null
  // Refitting the header costs a layout read. A new slip has no cached age, even if its timestamp is missing.
  const displayedAge = new WeakMap<HTMLElement, string>()
  const tick = (unix: number) => {
    slips.each(({ ask, folded, w }, paper) => {
      const age = paper.querySelector('em')
      if (!age) return
      const { n, unit } = spanOf(unix - (ask.askedAt ?? unix))
      const elapsed = ask.askedAt === null ? '' : `${n}${unit}${folded && w < WITH_THE_LAST_LETTER ? '' : '째'}`
      if (displayedAge.get(age) === elapsed) return
      displayedAge.set(age, elapsed)
      put(age, elapsed)
      const title = paper.querySelector('h2 b')
      if (!(title instanceof HTMLElement)) return
      const extra = paper.querySelector('h2 i')
      if (extra instanceof HTMLElement) extra.hidden = false
      let name = askedBy(ask.keeper, title.clientWidth, measure)
      if (extra instanceof HTMLElement && name.clipped) {
        extra.hidden = true
        name = askedBy(ask.keeper, title.clientWidth, measure)
      }
      title.style.fontSize = `${name.size}px`
      put(title, name.head + name.tail)
    })
  }
  return {
    place(paper, asks, unix) {
      const { body: at, strip: along, more } = paper
      body.style.cssText = `left:${at.x}px;top:${at.y}px;width:${at.w}px;height:${at.h}px`
      asked = asks ?? []
      piled = more?.asks ?? []
      body.classList.toggle('calm', asked.length === 0)
      put(count, asks === null ? '–' : String(asks.length))
      strip.hidden = along === null
      if (along !== null) strip.style.cssText = `left:${along.x}px;top:${along.y}px;width:${along.w}px;height:${along.h}px`
      slips.sync(paper.slips)
      rest.hidden = more === null
      if (more !== null) { rest.style.cssText = `left:${more.x}px;top:${more.y}px;width:${more.w}px;height:${more.h}px`; put(rest.firstElementChild, `+${more.asks.length}`) }
      // While the questions cannot be read, the bell remembers the ones it rang for.
      if (asks !== null) {
        const heard = before
        if (heard !== null && asks.some(({ id }) => !heard.has(id))) { bell.replaceChildren(drawn(BELL)); bell.classList.add('rings') }
        before = new Set(asks.map(({ id }) => id))
      }
      tick(unix)
    },
    shine(light) {
      slips.each(({ ask }, paper) => { paper.classList.toggle('dim', !light.ask(ask)) })
      rest.classList.toggle('dim', !asked.some((ask) => piled.includes(ask.id) && light.ask(ask)))
    },
    tick,
  }
}
