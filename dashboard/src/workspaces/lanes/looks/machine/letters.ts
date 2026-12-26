/** The paper strip with the questions, and the bell that prints it. */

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
  const slips = keyed<Slip>(layer, ({ ask }) => ask.id, () => el('div', 'slip'), (slip, paper) => {
    const { ask, words, face, x, y, w, h } = slip, made = JSON.stringify([ask.text, ask.keeper, ask.questionCount, words, Math.round(face), Math.round(w)])
    paper.style.cssText = `left:${x}px;top:${y}px;width:${w}px;height:${h}px`
    if (paper.dataset.made === made) return
    paper.dataset.made = made
    paper.classList.toggle('folded', words === null)
    const picture = faces.make(ask.keeper, face), age = el('em', '')
    if (words === null) { paper.replaceChildren(picture, age); return }
    const head = el('h2', ''), room = w - face - 46, extra = ask.questionCount > 1 && room > 215 ? el('i', '', `질문 ${ask.questionCount}개`) : null
    const name = askedBy(ask.keeper, room - 62 - (extra === null ? 0 : 58), measure), title = el('b', '', name.head + name.tail)
    title.style.fontSize = `${name.size}px`
    head.append(title, age, ...extra === null ? [] : [extra])
    const text = el('p', '', ask.text)
    text.style.cssText = `font-size:${words.size}px;-webkit-line-clamp:${words.lines}`
    const column = el('div', 'words')
    column.append(head, text)
    paper.replaceChildren(picture, column)
  })
  layer.append(body)

  let before: ReadonlySet<string> | null = null
  const tick = (unix: number) => {
    slips.each(({ ask, words, w }, paper) => {
      const { n, unit } = spanOf(unix - (ask.askedAt ?? unix))
      put(paper.querySelector('em'), ask.askedAt === null ? '' : `${n}${unit}${words === null && w < WITH_THE_LAST_LETTER ? '' : '째'}`)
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
