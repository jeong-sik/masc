/** Drafts that a person changes by hand. The studio draws a page with every change, and the board shows it as soon as it is
 *  here. Nothing of it is kept until the person makes a new draft of it. */

import { computed, signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import type { MeasuredElement, Results, Shot } from './design-answers'
import {
  forStudio, give, givenTo, laid, NOTHING, ordered, placedOn, reachOn, screensOf, slotAt, slotBeside, STILL, sum,
  type Changes, type Given, type Reach,
} from './design-by-hand-changes'
import type { Elements, Measurements, Point } from './design-elements'
import type { Line } from './design-line'
import type { Shelf } from './design-pictures'
import type { DesignStore } from './design-store'

/** What a press on a draft is for: to change an element, or to say something about a place. */
export type Tool = 'change' | 'say'

/** From where the places of elements count: the top left of the page, or that of the box around them. */
export type Origin = 'page' | 'around'

/** A page, and the changes that it was drawn with. */
export interface Sight { readonly shot: Shot; readonly changes: Changes }

export type Standing =
  | { readonly kind: 'still' | 'drawing' | 'keeping' }
  | { readonly kind: 'failed'; readonly say: string }

/** The changes to one draft. */
export interface ByHand {
  readonly changes: ReadonlySignal<Changes>
  readonly isChanged: ReadonlySignal<boolean>
  readonly standing: ReadonlySignal<Standing>
  readonly canUndo: ReadonlySignal<boolean>
  readonly canRedo: ReadonlySignal<boolean>
  /** What the person sees of a page. `own` is the picture that the draft has of it. */
  sight(own: Shot): Sight
  /** Has this page drawn with every change, until the returned function is called. */
  work(own: Shot): () => void
  /** While the pointer holds an element, the page under it is not exchanged. */
  hold(isHeld: boolean): void
  /** Several changes of the same `step` that follow each other at once are taken back together. */
  change(next: (now: Changes) => Changes, step?: string): void
  undo(): void
  redo(): void
  clear(): void
  /** Tries again to draw what could not be drawn. */
  retry(): void
  /** Makes a new draft, and says its number. Without one, `standing` says why. */
  keep(note: string): Promise<number | null>
}

export interface Hands {
  readonly tool: Signal<Tool>
  readonly origin: Signal<Origin>
  /** Whether the numbers of an element lie open beside the words about it, on a question. */
  readonly numbers: Signal<boolean>
  /** Whether a gift counts at every place of a part. */
  readonly every: Signal<boolean>
  /** Whether it counts only on screens like the one on display. */
  readonly narrow: Signal<boolean>
  of(design: string, draft: number): ByHand
}

interface Parts {
  readonly line: Line
  readonly shelf: Shelf
  readonly elements: Elements
  readonly store: DesignStore
}

/** An arrow key that is held down, or a colour under the pointer, changes one thing many times over. */
const ONE_STEP_MS = 700

/** Why a picture does not come, or nothing once it is here. */
function arrival(shelf: Shelf, sha: string): Promise<string | null> {
  return new Promise((resolve) => {
    const letGo = shelf.want([sha])
    const stop = shelf.picture(sha).subscribe((now) => {
      if (now.kind === 'coming') return
      // It can be here from the start, before there is anything to stop.
      queueMicrotask(() => { stop(); letGo() })
      resolve(now.kind === 'failed' ? now.say : null)
    })
  })
}

function openHand({ line, shelf, elements, store }: Parts, design: string, draft: number): ByHand {
  const changes = signal<Changes>(NOTHING)
  const past = signal<readonly Changes[]>([])
  const future = signal<readonly Changes[]>([])
  const sights = signal<Readonly<Record<string, Sight>>>({})
  const drawing = signal(false)
  const keeping = signal(false)
  const trouble = signal<string | null>(null)
  /** Every page that was drawn, by its changes and its frame. A step back needs no other drawing. */
  const drawn = new WeakMap<Changes, Readonly<Record<string, Shot>>>()
  let page: Shot | null = null
  let held = false
  let last = { step: '', at: 0 }

  const measuredIn = ({ frame, picture }: Shot) => elements.of({ design, draft, frame, picture })
  /** An engine measured this before it could say how an element takes its room. */
  function isBare(own: Shot): boolean {
    const measured = measuredIn(own).peek()
    return measured.kind === 'here' && measured.elements.length > 0 && measured.elements.every(({ room }) => room === undefined)
  }
  /** The page with all of the changes, when it was drawn before. */
  function sightNow(own: Shot): Sight | undefined {
    const now = changes.peek()
    const shot = now === NOTHING && !isBare(own) ? own : drawn.get(now)?.[own.frame]
    return shot && { shot, changes: now }
  }
  function show(frame: string, sight: Sight) {
    const now = sights.peek()[frame]
    if (now?.shot !== sight.shot || now.changes !== sight.changes) sights.value = { ...sights.peek(), [frame]: sight }
  }
  function settle() {
    if (page === null || held) return
    const sight = sightNow(page)
    if (sight === undefined) void draw()
    else show(page.frame, sight)
  }

  async function take(own: Shot, asked: Changes, answer: Results['hand_preview']): Promise<string | null> {
    const { picture, width, height, ...measurements } = answer
    const { frame } = own
    elements.keep({ design, draft, frame, picture }, measurements)
    const why = await arrival(shelf, picture)
    if (why !== null) return why
    const shot: Shot = { frame, width, height, picture, glance: picture }
    drawn.set(asked, { ...drawn.get(asked), [frame]: shot })
    // The studio drew the draft itself again for this, and has other pictures of it now.
    if (isBare(own)) void store.readDesign(design)
    // The person can have gone on, and then this is the nearest there is, or back to something that was drawn before.
    if (!held && page?.frame === frame) show(frame, sightNow(own) ?? { shot, changes: asked })
    return null
  }

  /** One drawing at a time, and always with the changes of that moment. */
  async function draw() {
    if (drawing.peek()) return
    drawing.value = true
    try {
      for (let own = page; own !== null && sightNow(own) === undefined; own = page) {
        const { frame } = own, asked = changes.peek()
        const isCurrent = () => changes.peek() === asked && page?.frame === frame
        const reply = await line.readIfCurrent('hand_preview', { design, draft, frame, changes: forStudio(asked) }, isCurrent)
        if (reply === null) continue
        const why = reply.ok ? await take(own, asked, reply.value) : reply.error
        if (why === null || !isCurrent()) continue
        trouble.value = why
        return
      }
    } finally {
      drawing.value = false
    }
  }

  function set(next: Changes) {
    changes.value = next.length === 0 ? NOTHING : next
    trouble.value = null
    settle()
  }
  function change(next: (now: Changes) => Changes, step = '') {
    const now = changes.peek(), then = next(now)
    // Put back where it was, nothing is to be drawn, and nothing to be taken back.
    if (JSON.stringify(then) === JSON.stringify(now)) return
    const at = performance.now()
    if (step === '' || step !== last.step || at - last.at > ONE_STEP_MS) past.value = [...past.peek(), now]
    last = { step, at }
    future.value = []
    set(then)
  }
  function turn(from: Signal<readonly Changes[]>, to: Signal<readonly Changes[]>) {
    const next = from.peek().at(-1)
    if (next === undefined) return
    from.value = from.peek().slice(0, -1)
    to.value = [...to.peek(), changes.peek()]
    last = { step: '', at: 0 }
    set(next)
  }

  return {
    changes,
    isChanged: computed(() => changes.value !== NOTHING),
    standing: computed<Standing>(() => keeping.value ? { kind: 'keeping' }
      : trouble.value !== null ? { kind: 'failed', say: trouble.value }
      : { kind: drawing.value ? 'drawing' : 'still' }),
    canUndo: computed(() => past.value.length > 0),
    canRedo: computed(() => future.value.length > 0),
    sight: own => sights.value[own.frame] ?? { shot: own, changes: NOTHING },
    work(own) {
      page = own
      const { frame, picture } = own
      elements.read({ design, draft, frame, picture })
      // What was measured can come later, and say that the page has to be drawn first.
      const stop = measuredIn(own).subscribe(settle)
      return () => {
        stop()
        if (page !== own) return
        page = null
        // Nobody works on it, and nothing is changed: the draft is seen as it is.
        if (changes.peek() === NOTHING) sights.value = {}
      }
    },
    hold(isHeld) {
      if (held === isHeld) return
      held = isHeld
      settle()
    },
    change,
    undo: () => turn(past, future),
    redo: () => turn(future, past),
    clear: () => change(() => NOTHING),
    retry() {
      trouble.value = null
      shelf.retry()
      settle()
    },
    async keep(note) {
      if (keeping.peek()) return null
      const asked = changes.peek()
      keeping.value = true
      trouble.value = null
      try {
        const became = await line.act('hand_apply', { design, draft, changes: forStudio(asked), note })
        if (became.kind !== 'done') {
          trouble.value = became.say
          return null
        }
        // They are in the new draft from now on.
        if (changes.peek() === asked) {
          past.value = []
          future.value = []
          set(NOTHING)
        }
        return became.value.draft
      } finally {
        keeping.value = false
      }
    },
  }
}

/** The changes stay with their draft for as long as the board is open. */
export function openHands(parts: Parts): Hands {
  const drafts = new Map<string, ByHand>()
  return {
    tool: signal<Tool>('say'), origin: signal<Origin>('page'), numbers: signal(false), every: signal(false), narrow: signal(false),
    of(design, draft) {
      const key = JSON.stringify([design, draft])
      const hand = drafts.get(key) ?? openHand(parts, design, draft)
      drafts.set(key, hand)
      return hand
    },
  }
}

/** A page of a draft with what the person changes in it. */
export interface Bench {
  readonly hands: Hands
  readonly hand: ByHand
  /** The picture that the draft has of this page. */
  readonly own: Shot
  /** All pages of the draft. */
  readonly pages: readonly Shot[]
}

/** An element of a page that the person changes. The picture of that was `drawn` with these changes, and measured then. `stay`
 *  keeps the element the chosen one, wherever the next picture shows it. */
export function graspOn(
  { hands, hand, own: { frame, width }, pages }: Bench, drawn: Changes, { elements }: Pick<Measurements, 'elements'>,
  item: MeasuredElement, stay: () => void = () => undefined,
) {
  const { mark } = item
  const screens = screensOf(width, pages.map(page => page.width))
  const reachWith = (every: boolean, narrow: boolean): Reach =>
    ({ every: every && item.part !== undefined, ...(narrow && screens !== undefined ? { only: screens } : {}) })
  const reach = () => reachWith(hands.every.peek(), hands.narrow.peek())
  const change = (next: (now: Changes) => Changes, step?: string) => {
    stay()
    hand.change(next, step)
  }
  const giveIt = (given: Given) => change(
    now => give(now, { kind: 'give', mark, frame, ...reach(), given }, width), `${mark} ${Object.keys(given).join()}`)
  const now = hand.changes.value
  const { box, outer, along } = placedOn(elements, now, drawn, width)[elements.indexOf(item)]
    ?? { box: item, outer: undefined, along: STILL }
  return {
    /** As the picture shows it. */
    measured: item,
    /** As the person has it now, and what holds it. */
    box, outer,
    given: givenTo(now, mark, width),
    /** The screens that are like this one. None when there is no other page. */
    screens,
    give: giveIt,
    /** Moves it on from where it is. */
    nudge(by: Point) {
      const { moved = STILL } = givenTo(hand.changes.peek(), mark, width)
      giveIt({ moved: sum(moved, by) })
    },
    hold: hand.hold,
    /** Lets it go so far from where the picture shows it. `isFree` leaves its turn among its neighbours as it is. */
    lay(far: Point, isFree = false) {
      const by = { x: far.x - along.x, y: far.y - along.y }
      const slot = isFree ? null : slotAt(elements, item, by)
      change(changes => laid(changes, drawn, { mark, frame, ...reach() }, by, slot, width))
    },
    /** Its next place in the row, or none at the end of that. */
    beside: (way: -1 | 1) => slotBeside(elements, item, now, drawn, way),
    step(way: -1 | 1) {
      const slot = slotBeside(elements, item, hand.changes.peek(), drawn, way)
      if (slot !== null) change(changes => ordered(changes, { kind: 'move', mark, ...slot }))
    },
    /** What it was given with the last choice counts there from now on. */
    reachTo(every: boolean, narrow: boolean) {
      const from = reach(), to = reachWith(every, narrow)
      hands.every.value = every
      hands.narrow.value = narrow
      change(changes => reachOn(changes, mark, from, to, width))
    },
  }
}
export type Grasp = ReturnType<typeof graspOn>
