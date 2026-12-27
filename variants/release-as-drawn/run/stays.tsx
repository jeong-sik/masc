// A page of React that uses the elements of a release, and changes what stands in
// them. Beside each stands the same, drawn from the start in a root of its own.
import { StrictMode, Suspense, lazy, useState, type ReactNode } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { flushSync } from 'react-dom'

interface State {
  readonly day: string | undefined
  readonly open: boolean
  readonly count: number
  readonly names: readonly string[]
  readonly slot: string | undefined
  readonly words: string | undefined
  readonly late: boolean
}
const E = { card: 'day-card', link: 'more-link', item: 'loaf-item' } as const
let release = () => {}
const Late = lazy(() => new Promise<{ default: () => ReactNode }>(done => { release = () => done({ default: () => <i>came late</i> }) }))

/** What a site can write. Every value of the state changes something in or on an element of the design. */
const Page = ({ day, open, count, names, slot, words, late }: State) => <>
  <E.card day={day} data-count={count}>
    {open && <p id="open">{count} left, <E.link to={day}>{names[0]}</E.link></p>}
    {count}개
    {names.map(name => <E.link key={name} to={name}>{name} {count}</E.link>)}
    <b slot={slot}>{day}</b>
  </E.card>
  <E.card day="Words">{words}</E.card>
  <E.link to="field"><input aria-label="note" /></E.link>
  <ul>{names.map(name => <E.item key={name} name={name}>{open ? <b>{count}</b> : count}</E.item>)}</ul>
  <Suspense fallback={<p>waiting</p>}><E.card day="Late">{late ? <Late /> : 'on time'}</E.card></Suspense>
</>

const START: State = { day: 'Thursday', open: false, count: 3, names: ['rye', 'oats', 'barley'], slot: undefined, words: 'some', late: false }
const STEPS: readonly (readonly [string, Partial<State>])[] = [
  ['an element comes', { open: true }], ['a number changes', { count: 2 }], ['the element goes', { open: false }], ['it comes and a number changes', { open: true, count: 5 }],
  ['a list turns round', { names: ['barley', 'oats', 'rye'] }], ['one goes', { names: ['barley', 'rye'] }], ['two come', { names: ['wheat', 'barley', 'spelt', 'rye'] }], ['all go', { names: [] }], ['some come back', { names: ['rye', 'oats'] }],
  ['one goes to a slot', { slot: 'more' }], ['an attribute changes', { day: 'Friday' }], ['it is taken away', { day: undefined }], ['it comes back', { day: 'Saturday' }], ['one leaves the slot', { slot: undefined }],
  ['words change', { words: 'other' }], ['words go', { words: undefined }], ['words come', { words: 'words' }], ['words are empty', { words: '' }], ['words come again', { words: 'again' }],
  ['everything at once', { day: 'Monday', open: false, count: 0, names: ['spelt', 'rye', 'wheat'], slot: 'more', words: 'last' }],
]

const said: string[] = []
for (const kind of ['error', 'warn'] as const) console[kind] = (...all: unknown[]) => { said.push(`${kind}: ${all.map(String).join(' ').slice(0, 600)}`) }
addEventListener('error', e => { said.push(`thrown: ${e.message}`) })
addEventListener('unhandledrejection', e => { said.push(`rejected: ${String(e.reason)}`) })

const settled = (ms = 30) => new Promise(done => { setTimeout(done, ms) })
/** React lets some time pass before it shows what was awaited, so that nothing flickers. */
const REVEALED = 1000
/** The markup without comments, with the attributes of each element in one order. */
function markup(root: Element): string {
  const copy = root.cloneNode(true) as Element, comments = document.createTreeWalker(copy, NodeFilter.SHOW_COMMENT), found: Node[] = []
  while (comments.nextNode()) found.push(comments.currentNode)
  for (const one of found) one.parentNode?.removeChild(one)
  for (const e of copy.querySelectorAll('*')) {
    const all = [...e.attributes].map(({ name, value }) => ({ name, value })).sort((a, b) => (a.name < b.name ? -1 : 1))
    for (const { name } of all) e.removeAttribute(name)
    // An element that was hidden for a while has an empty style after that.
    for (const { name, value } of all) if (name !== 'style' || value) e.setAttribute(name, value)
  }
  copy.normalize()
  return copy.innerHTML
}

async function go() {
  const here = document.getElementById('here')!, there = document.getElementById('there')!, wrong: string[] = []
  let set: (next: State) => void = () => {}, now = START
  const Changing = () => { const [state, change] = useState(START); set = change; return <Page {...state} /> }
  const root = createRoot(here)
  flushSync(() => root.render(<StrictMode><Changing /></StrictMode>))
  await settled()
  const field = here.querySelector('input')!
  field.focus()
  field.value = 'half a word'
  const compare = async (step: string) => {
    let fresh: Root | undefined = createRoot(there)
    flushSync(() => fresh!.render(<StrictMode><Page {...now} /></StrictMode>))
    await settled()
    const [is, wanted] = [markup(here), markup(there)]
    fresh.unmount()
    fresh = undefined
    if (is !== wanted) wrong.push(`${step}: ${is}\n   and not ${wanted}`)
    if (document.activeElement !== field || field.value !== 'half a word') wrong.push(`${step}: the field is no longer written in`)
  }
  await compare('at first')
  for (const [step, change] of STEPS) { now = { ...now, ...change }; flushSync(() => set(now)); await settled(); await compare(step) }
  // While something in it is awaited, React hides an element, and shows it again when that has come.
  const card = [...here.querySelectorAll(E.card)].at(-1)!, shown = () => getComputedStyle(card).display, boxes = [shown()]
  now = { ...now, late: true }
  flushSync(() => set(now))
  await settled()
  boxes.push(shown())
  release()
  await settled(REVEALED)
  boxes.push(shown())
  await compare('what was awaited has come')
  root.unmount()
  return { steps: STEPS.length, wrong, boxes, left: here.innerHTML, said }
}
Object.assign(globalThis, { go })
