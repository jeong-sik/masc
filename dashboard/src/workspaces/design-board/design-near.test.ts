// Whoever comes near a picture sees the page that it was taken of, and no other one.

import { signal, type ReadonlySignal } from '@preact/signals-react'
import { act, cleanup, render, renderHook, waitFor } from '@testing-library/react'
import { Profiler } from 'react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { designQuestionLink } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import type { Shot } from './design-answers'
import { DesignBoard } from './design-board'
import { Leaf, useNear } from './design-leaf'
import { partsOf, shared } from './design-lie'
import { Near } from './design-near'
import type { Picture, Shelf } from './design-pictures'
import { answered } from './design-still'

const { bringToRest } = vi.hoisted(() => ({ bringToRest: vi.fn() }))
vi.mock('./design-still', async original => ({ ...await original<typeof import('./design-still')>(), bringToRest }))

const originalFetch = globalThis.fetch
const HTML = '<!DOCTYPE html>\n<html lang="ko"><head><style>h1 { color: teal }</style></head><body><h1>바쁜빵</h1></body></html>'

/** A page as it should be, in a window that scrolls. */
function atRest() {
  let row = 0
  const view = { get scrollY() { return row }, scrollTo({ top }: { readonly top: number }) { row = top } }
  return ok({ view, tied: [] })
}

beforeEach(() => {
  bringToRest.mockReset().mockImplementation(async () => atRest())
  // Everything is in sight.
  vi.stubGlobal('IntersectionObserver', class {
    readonly #tell: (entries: readonly object[]) => void
    constructor(tell: (entries: readonly object[]) => void) { this.#tell = tell }
    observe(target: Element) { this.#tell([{ target, isIntersecting: true }]) }
    unobserve() { return undefined }
    disconnect() { return undefined }
  })
})

afterEach(() => {
  cleanup()
  document.querySelector('meta[property="csp-nonce"]')?.remove()
  localStorage.clear()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  globalThis.fetch = originalFetch
})

let count = 0

function watchCards(table: HTMLElement) {
  const observed = new Set<Element>()
  type Change = Pick<IntersectionObserverEntry, 'target' | 'isIntersecting'>
  let notify: (changes: Change[]) => void
  vi.stubGlobal('IntersectionObserver', class {
    constructor(tell: typeof notify) { notify = tell }
    observe(card: Element) { observed.add(card) }
    unobserve(card: Element) { observed.delete(card) }
    disconnect() { observed.clear() }
  })
  const active = new Set<readonly unknown[]>()
  const shelf: Pick<Shelf, 'want'> = {
    want(files) {
      active.add(files)
      return () => { active.delete(files) }
    },
  }
  const ref = { current: table }
  const { unmount } = renderHook(() => useNear(ref, shelf))
  return { observed, notify: (changes: Change[]) => act(() => notify(changes)), unmount, wanted: () => [...active].flat() }
}

it('keeps both copies eligible for retry and stops tracking them together once the image is ready', async () => {
  const file = signal<Picture>({ kind: 'coming', share: 0 })
  const shelf: Shelf = { picture: () => file, want: () => () => undefined, retry: vi.fn(), close: vi.fn() }
  const shot: Shot = { frame: '390', width: 390, height: 900, picture: 'one', glance: 'one' }
  const changed = vi.fn()
  const { container, getAllByText } = render(html`
    <${Profiler} id="drafts" onRender=${changed}>
      <${Leaf} shelf=${shelf} shot=${shot} /><${Leaf} shelf=${shelf} shot=${shot} />
    <//>`)
  const deliver = (next: Picture) => act(async () => { file.value = next })
  expect(container.querySelectorAll('[data-coming]')).toHaveLength(2)
  const { observed, notify, wanted } = watchCards(container)
  const visible = [...observed].map(target => ({ target, isIntersecting: true }))
  notify(visible)
  expect(wanted()).toEqual(['one'])
  changed.mockClear()
  await deliver({ kind: 'coming', share: 0.25 })
  await deliver({ kind: 'coming', share: 0.75 })
  expect(changed).not.toHaveBeenCalled()
  await deliver({ kind: 'failed', say: '전송 중단' })
  expect(getAllByText('전송 중단')).toHaveLength(2)
  expect(observed.size).toBe(2)
  expect(wanted()).toEqual(['one'])
  await deliver({ kind: 'coming', share: 0 })
  expect(container.querySelectorAll('[data-coming]')).toHaveLength(2)
  await deliver({ kind: 'here', url: 'blob:one' })
  expect([...container.querySelectorAll('img')].map(image => image.src)).toEqual(['blob:one', 'blob:one'])
  expect(container.querySelector('[data-coming]')).toBeNull()
  await waitFor(() => expect(observed.size).toBe(0))
  expect(wanted()).toEqual([])
  // A delivery already queued by the browser cannot request the image again.
  notify(visible)
  expect(wanted()).toEqual([])
})

it('drops work that scrolled away, keeping a shared picture until both cards leave', () => {
  const table = document.createElement('div')
  const shas = ['a', 'b', 'a']
  const cards = shas.map(sha => {
    const card = document.createElement('span')
    card.dataset.sha = sha
    table.append(card)
    return card
  })
  const { observed, notify, unmount, wanted } = watchCards(table)
  expect([...observed]).toEqual(cards)
  expect(wanted()).toEqual([])
  notify(cards.map(target => ({ target, isIntersecting: true })))
  expect(wanted()).toEqual(['a', 'b'])
  notify([{ target: cards[0]!, isIntersecting: false }])
  expect(wanted()).toEqual(['b', 'a'])
  notify([{ target: cards[2]!, isIntersecting: false }])
  expect(wanted()).toEqual(['b'])
  notify([{ target: cards[0]!, isIntersecting: true }])
  expect(wanted()).toEqual(['a', 'b'])
  unmount()
  expect(wanted()).toEqual([])
  expect(observed.size).toBe(0)
})

it('follows a replacement card even when the picture list does not change', async () => {
  const table = document.createElement('div')
  const card = () => {
    const link = document.createElement('a')
    const leaf = document.createElement('span')
    leaf.dataset.sha = 'same-picture'
    link.append(leaf)
    return { link, leaf }
  }
  const first = card()
  const next = card()
  table.append(first.link)
  const { observed, notify, unmount, wanted } = watchCards(table)
  expect([...observed]).toEqual([first.leaf])
  table.replaceChildren(next.link)
  await waitFor(() => expect([...observed]).toEqual([next.leaf]))
  notify([{ target: first.leaf, isIntersecting: true }])
  expect(wanted()).toEqual([])
  notify([{ target: next.leaf, isIntersecting: true }])
  expect(wanted()).toEqual(['same-picture'])
  next.leaf.dataset.sha = 'new-picture'
  await waitFor(() => expect(wanted()).toEqual(['new-picture']))
  table.replaceChildren(first.link)
  await waitFor(() => expect(wanted()).toEqual([]))
  expect([...observed]).toEqual([first.leaf])
  unmount()
  expect(wanted()).toEqual([])
  expect(observed.size).toBe(0)
})

/** A picture of a phone with two points for each pixel, and its page, which is one and a half windows high. */
function lay() {
  const [picture, sha] = [`picture-${count += 1}`, `page-${count}`]
  const files = new Map<string, ReadonlySignal<Picture>>([
    [picture, signal<Picture>({ kind: 'here', url: 'blob:picture', points: 780 })],
    [sha, signal<Picture>({ kind: 'here', url: 'blob:page', text: HTML })],
  ])
  const shelf: Shelf = { picture: name => files.get(name)!, want: () => () => undefined, retry: () => undefined, close: () => undefined }
  const shot: Shot = { frame: '390', width: 390, height: 1266, picture, glance: picture }
  const at = (scale: number) =>
    html`<${Near} shelf=${shelf} page=${{ sha, design: 'slow-bread', draft: 2 }} shot=${shot} scale=${scale} />`
  const view = render(at(2))
  return {
    zoom: (scale: number) => view.rerender(at(scale)),
    frames: () => [...view.container.querySelectorAll('iframe')],
    seen: () => [...view.container.querySelectorAll<HTMLElement>('.db-near-window')].filter(one => one.style.visibility !== 'hidden'),
  }
}

it('lays the page over its picture only for whoever comes nearer than the points of the picture', async () => {
  const { zoom, frames, seen } = lay()
  expect(frames()).toHaveLength(0)

  zoom(2.5)
  expect(frames().map(frame => frame.getAttribute('sandbox'))).toEqual(['allow-same-origin', 'allow-same-origin'])
  // Until the page is at rest there is the picture.
  expect(seen()).toHaveLength(0)
  await waitFor(() => expect(seen()).toHaveLength(2))

  zoom(1)
  expect(frames()).toHaveLength(0)
})

it('leaves a picture alone whose page comes out in another way here, and says why once', async () => {
  const said = vi.spyOn(console, 'warn').mockImplementation(() => undefined)
  bringToRest.mockImplementation(async () => err('it is 1300px high here and 1266px on its picture'))
  const { zoom, frames } = lay()
  zoom(4)
  await waitFor(() => expect(said).toHaveBeenCalledOnce())
  expect(said.mock.lastCall?.[0]).toContain('slow-bread/2 at 390')
  expect(frames()).toHaveLength(0)
  zoom(1)
  zoom(4)
  expect(frames()).toHaveLength(0)
  expect(said).toHaveBeenCalledOnce()
})

it('lays a page out in pixels when it comes out wrong in the points of the screen', async () => {
  vi.stubGlobal('devicePixelRatio', 2)
  const said = vi.spyOn(console, 'warn').mockImplementation(() => undefined)
  bringToRest.mockImplementation(async (view: Window) => {
    const frame = [...document.querySelectorAll('iframe')].find(({ contentWindow }) => contentWindow === view)
    return frame?.style.zoom === '1' ? atRest() : err('it is 1300px high here and 1266px on its picture')
  })
  const { seen } = lay()
  await waitFor(() => expect(seen()).toHaveLength(2))
  expect(said).not.toHaveBeenCalled()
})

it('does not take a page for another one because it was taken away while it loaded', async () => {
  let loaded: ((came: unknown) => void) | undefined
  bringToRest.mockImplementation(() => new Promise(resolve => { loaded = resolve }))
  const { zoom, frames } = lay()
  zoom(4)
  await waitFor(() => expect(loaded).toBeDefined())
  zoom(1)
  loaded?.(err('its window is 0x0 and not 390x844'))
  await new Promise(resolve => { setTimeout(resolve) })
  zoom(4)
  expect(frames()).toHaveLength(2)
})

it('gives the styles of a page the mark that the policy of the dashboard lets in, and adds nothing else', () => {
  const mark = document.createElement('meta')
  mark.setAttribute('property', 'csp-nonce')
  mark.setAttribute('nonce', 'of-this-answer')
  document.head.append(mark)
  const { zoom, frames } = lay()
  zoom(4)
  expect(frames()[0]?.getAttribute('srcdoc')).toBe(HTML.replace('<style>', '<style nonce="of-this-answer">'))
})

it('asks for the page of the picture on display, and not for that of a draft that was drawn again', async () => {
  const board = `near-${count += 1}`
  const shots = (fill: string): readonly Shot[] =>
    [{ frame: '390', width: 390, height: 900, picture: fill.repeat(64), glance: fill.repeat(64) }]
  const studio = designStudio({
    installation: board,
    designs: [{
      design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'],
      drafts: [aDraft(2, shots('2'), { page: 'b'.repeat(64) }), aDraft(1, shots('3'), { page: 'a'.repeat(64) })],
      rounds: [aRound('slow-bread', 1, { 1: shots('1'), 2: shots('2') }, [1, 2])],
    }],
  })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    return isLaneAddonsRelayUrl(url) ? Response.json(studio.addons()) : await studio.fetch(url, init) ?? Response.json({})
  }) as typeof fetch
  authSession.value = makeSignedInSession()
  resetRouterForTests(designQuestionLink(board, { design: 'slow-bread', round: 1 }))
  render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)

  const pages = () => studio.calls.filter(({ kind }) => kind === 'page')
  await waitFor(() => expect(pages()).toHaveLength(1))
  const pictures = () => studio.calls.filter(({ kind }) => kind === 'pictures').flatMap(({ of }) => of as readonly unknown[])
  await waitFor(() => expect(pictures()).toHaveLength(2))
  expect(pages()).toEqual([{ kind: 'page', design: 'slow-bread', draft: 2, from: 0 }])
})

it('covers a page with windows as high as its screen, the last one at the end of the page', () => {
  expect(partsOf(600, 900)).toEqual([{ from: 0, to: 600, scroll: 0 }])
  expect(partsOf(900, 900)).toEqual([{ from: 0, to: 900, scroll: 0 }])
  expect(partsOf(2000, 900)).toEqual([
    { from: 0, to: 900, scroll: 0 }, { from: 900, to: 1800, scroll: 900 }, { from: 1800, to: 2000, scroll: 1100 },
  ])
})

it('uses a window again for what comes into sight, and leaves the others where they are', () => {
  expect(shared([], [0, 1])).toEqual([0, 1])
  expect(shared([0, 1], [1, 2])).toEqual([2, 1])
  expect(shared([2, 1], [1])).toEqual([2, 1])
  expect(shared([2, 1], [1, 2, 3])).toEqual([2, 1, 3])
})

it('answers what a page asks about the device and the person for the browser that drew it', () => {
  const [light, darkPhone] = [{ dark: false, touched: false }, { dark: true, touched: true }]
  expect(answered('(hover: hover) and (min-width: 600px)', light)).toBe('(min-width: 0px) and (min-width: 600px)')
  expect(answered('(hover: hover)', darkPhone)).toBe('(max-width: 0px)')
  expect(answered('(any-pointer: coarse)', darkPhone)).toBe('(min-width: 0px)')
  expect(answered('not (hover)', darkPhone)).toBe('not (max-width: 0px)')
  expect(answered('(prefers-reduced-motion: reduce)', light)).toBe('(max-width: 0px)')
  expect(answered('(prefers-color-scheme: dark)', light)).toBe('(max-width: 0px)')
  expect(answered('(prefers-color-scheme: dark)', darkPhone)).toBe('(min-width: 0px)')
})
