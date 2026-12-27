// A page of React that uses the elements of a release, and changes what stands in
// them. Beside each stands the same, drawn from the start in a root of its own.
import { StrictMode, useState } from 'react'
import { createRoot, hydrateRoot, type Root } from 'react-dom/client'
import { flushSync } from 'react-dom'
import { E, Page, release, START, type State } from './stays-page'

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
/** React wakes up what a server has sent, and changes it then. The scripts of the elements come `late` or have run before that. */
async function wake(late: readonly string[]) {
  const here = document.getElementById('here')!, there = document.getElementById('there')!, wrong: string[] = [], sent = here.querySelector(E.card)!, drawn = sent.hasAttribute('data-drawn')
  let set: (next: State) => void = () => {}, now = START
  const Changing = () => { const [state, change] = useState(START); set = change; return <Page {...state} /> }
  hydrateRoot(here, <StrictMode><Changing /></StrictMode>, { onRecoverableError: e => { said.push(`drawn anew: ${String(e).slice(0, 300)}`) } })
  await settled(REVEALED)
  for (const src of late) document.body.append(Object.assign(document.createElement('script'), { src }))
  await Promise.all(Object.values(E).map(name => customElements.whenDefined(name)))
  await settled()
  const stayed = here.contains(sent)
  for (const [step, change] of [['at first', {}], ...STEPS] as const) {
    now = { ...now, ...change }
    flushSync(() => set(now))
    await settled()
    const fresh = createRoot(there)
    flushSync(() => fresh.render(<StrictMode><Page {...now} /></StrictMode>))
    await settled()
    if (markup(here) !== markup(there)) wrong.push(`${step}: ${markup(here)}\n   and not ${markup(there)}`)
    fresh.unmount()
  }
  return { drawn, stayed, wrong, said }
}
// Where an error of React has emptied the page, what comes after it fails too. What React said is told with that.
const told = <T extends readonly unknown[], U>(work: (...all: T) => Promise<U>) => (...all: T) => work(...all).catch((e: unknown) => { throw new Error(`${String(e)}. Before that React said: ${said.join('; ') || 'nothing'}`) })
Object.assign(globalThis, { go: told(go), wake: told(wake) })
