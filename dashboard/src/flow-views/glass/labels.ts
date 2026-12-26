/** Everything written on the stone that is no row and no receiver: the questions, how many work, and what is not there. */

import { at, el, keyed, put } from '../kit/elements'
import { facesWith } from '../kit/faces'
import type { Lighting } from '../kit/lighting'
import { amount, type Measure } from '../kit/words'
import { runningCount } from '../../lib/keeper-activity'
import { activityCount, type FlowScene } from '../scene'
import { edgeAt } from './beams'
import { FACE } from './fonts'
import { askText, type Letter } from './letters'
import type { Plan } from './plan'
import { rowLabels, spanInto } from './row-labels'
import { standLabels } from './stand-labels'

export interface Labels {
  readonly showsName: (keeper: string) => boolean
  readonly place: (scene: FlowScene, plan: Plan) => void
  readonly tick: (unix: number) => void
  readonly shine: (plan: Plan, shine: Lighting) => void
  readonly refreshFaces: () => void
  /** How much each flow has just brought, beside the place where its light leaves the window. */
  readonly news: (plan: Plan, fresh: ReadonlyMap<string, number>) => void
  /** Words beside a thing or a hand: a name that has no room of its own, or why a line cannot lead there. */
  readonly say: (words: { readonly text: string; readonly x: number; readonly y: number; readonly refused: boolean } | null) => void
}

/** How many work. Null when that was not read: a paused Keeper is known to rest, and says nothing about the others. */
export function howMany({ keepers }: FlowScene): { readonly number: string; readonly lines: readonly string[] } | null {
  const { kind, running, unread } = activityCount(keepers)
  if (kind === 'unknown') return null
  return { number: runningCount(running, unread, amount), lines: [`/ ${amount(keepers.length)}명이`, '일합니다'] }
}

const unseenLines = ({ keepers }: FlowScene) => [`Keeper ${amount(keepers.length)}명`, '작업 상태 모름']

export function vigilWidth(scene: FlowScene, measure: Measure): number {
  const known = howMany(scene), lines = known?.lines ?? unseenLines(scene)
  return Math.max(...lines.map((line) => measure(line, `600 15px ${FACE.korean}`))) + (known === null ? 0 : measure(known.number, `700 58px ${FACE.number}`) + 10) + 24
}

export function labelsIn(layer: HTMLElement, portrait: (keeper: string) => HTMLImageElement | null, measure: Measure): Labels {
  const faces = facesWith(portrait)
  const letters = keyed<Letter>(layer, (l) => `${l.ask.id} ${l.open}`, (l) => {
    const made = el('div', l.open ? 'letter' : 'letter folded', faces.make(l.ask.keeper, l.open ? 58 : 46))
    if (l.open) made.append(el('p', ''), el('span', 'pressed'))
    return made
  }, (l, element) => {
    at(element, l.x, l.y)
    element.style.width = `${l.w}px`
    if (!l.open) return
    put(element.querySelector('p'), askText(l.ask))
  })

  const vigil = el('div', 'vigil', el('b', ''), el('small', '')), more = el('div', 'more')
  const nobody = el('p', 'nobody'), noFlows = el('p', 'nobody'), words = el('div', 'words')
  layer.append(vigil, more, nobody, noFlows, words)
  const news = keyed<{ readonly flow: string; readonly count: number; readonly x: number; readonly y: number }>(layer, (n) => n.flow, () => el('div', 'news'), (n, element) => {
    at(element, n.x, n.y)
    put(element, `+${amount(n.count)}`)
  })
  const completeNames = new Set<string>()
  const rows = rowLabels(layer, faces, measure, completeNames)
  const stands = standLabels(layer, faces, measure, completeNames)

  return {
    showsName: keeper => completeNames.has(keeper),
    place(scene, plan) {
      completeNames.clear()
      const known = new Map(scene.keepers.map((k) => [k.name, k]))
      letters.sync(plan.strip.letters)
      rows.place(plan, known)
      stands.place(plan, (keeper) => known.get(keeper)?.activity !== 'unobserved')
      const count = howMany(scene)
      put(vigil.firstElementChild, count?.number ?? '')
      put(vigil.lastElementChild, (count?.lines ?? unseenLines(scene)).join('\n'))
      more.hidden = plan.strip.more === null
      if (plan.strip.more !== null) { put(more, `외 ${plan.strip.more.asks.length}건`); at(more, plan.strip.more.x, plan.strip.more.y) }
      nobody.hidden = scene.keepers.length > 0
      put(nobody, 'Keeper가 없습니다')
      at(nobody, plan.width - 420, plan.height / 2)
      noFlows.hidden = scene.flows === null || scene.flows.length > 0
      put(noFlows, '흐름이 없습니다')
      at(noFlows, plan.window.x + plan.window.w + 60, plan.height / 2)
    },
    tick(unix) {
      letters.each(({ ask, open }, element) => { if (open && ask.askedAt !== null) spanInto(element.querySelector('.pressed'), unix - ask.askedAt, '', '') })
      rows.tick(unix)
    },
    shine(plan, shine) {
      letters.each((l, element) => { element.classList.toggle('off', !shine.whole && !shine.ask(l.ask)) })
      rows.shine(plan, shine)
      stands.shine(plan, shine)
    },
    refreshFaces: faces.refresh,
    news({ window: w }, fresh) {
      news.sync(w.panes.flatMap(({ flow, y, h }) => {
        const count = fresh.get(flow.id), middle = w.y + y + Math.min(h / 2, 18)
        return count === undefined ? [] : [{ flow: flow.id, count, x: edgeAt(w, middle) - 4, y: middle }]
      }))
    },
    say(said) {
      words.hidden = said === null
      if (said === null) return
      put(words, said.text)
      words.classList.toggle('refused', said.refused)
      at(words, said.x, said.y)
    },
  }
}
