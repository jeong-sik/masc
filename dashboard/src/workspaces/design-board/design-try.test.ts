// A draft to try out: its page in the place of its picture, with nothing on it that leads away.
// How it looks and what a hand does to it is held against a browser in e2e/theme-design-try.mjs.

import { signal, type ReadonlySignal } from '@preact/signals-react'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designDraftLink } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, designStudio, type KeptDesign } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import type { Shot } from './design-answers'
import { DesignBoard } from './design-board'
import { scaleFor, wholeFor, windowOn } from './design-lie'
import { findingPlaces, keepHere } from './design-live'
import type { DraftPage, Picture, Shelf } from './design-pictures'
import { useStand, type Stand } from './design-stand'
import { answered, screenOf, type Screen } from './design-still'
import { Tried } from './design-try'

const { bringToLife } = vi.hoisted(() => ({ bringToLife: vi.fn() }))
vi.mock('./design-live', async original => ({ ...await original<typeof import('./design-live')>(), bringToLife }))

const originalFetch = globalThis.fetch

beforeEach(() => { bringToLife.mockReset().mockResolvedValue(undefined) })

afterEach(() => {
  cleanup()
  localStorage.clear()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  vi.restoreAllMocks()
  globalThis.fetch = originalFetch
})

let count = 0

/** A draft of a page that is 2000 pixels high, on a stage that draws it at half its size. */
function lay(file: Picture, more: { readonly page?: DraftPage | undefined; readonly stands?: boolean } = {}) {
  const sha = `page-${count += 1}`
  const kept: ReadonlySignal<Picture> = signal(file)
  const retry = vi.fn()
  const shelf: Shelf = { picture: () => kept, want: () => () => undefined, retry, close: () => undefined }
  const shot: Shot = { frame: '390', width: 390, height: 2000, picture: `picture-${count}`, glance: `picture-${count}` }
  const given = { page: { sha, design: 'slow-bread', draft: 2 }, stands: true, ...more }
  const at = (stands: boolean) => html`
    <${Tried}
      shelf=${shelf} shot=${shot} page=${given.page} name="2번" screen=${screenOf(shot)} scale=${0.5} from=${600} stands=${stands}
    >그 그림<//>`
  const view = render(at(given.stands))
  return {
    retry,
    comesToFront: (stands: boolean) => view.rerender(at(stands)),
    windows: () => [...view.container.querySelectorAll('iframe')],
  }
}
const here: Picture = { kind: 'here', url: 'blob:page', text: '<!DOCTYPE html>\n<html lang="ko"><head></head><body><h1>바쁜빵</h1></body></html>' }

it('opens the page in a window of its frame, at the row of the picture, and lets it do nothing by itself', async () => {
  const { windows } = lay(here)
  const [window] = windows()
  expect(windows()).toHaveLength(1)
  // Never with scripts: a page of the same origin that had them could take its sandbox away.
  expect(window?.getAttribute('sandbox')).toBe('allow-same-origin allow-forms')
  expect(window?.title).toBe('2번 써 보기')
  expect([window?.style.width, window?.style.height]).toEqual(['390px', '844px'])
  await waitFor(() => expect(window?.dataset.open).toBeDefined())
  expect(bringToLife).toHaveBeenCalledOnce()
  expect(bringToLife.mock.lastCall?.slice(1)).toEqual([{ width: 390, height: 844, fixed: false, dark: false, touched: true }, 600])
  expect(screen.queryByText('그 그림')).toBeNull()
})

it('shows the picture until the page is ready', async () => {
  let ready: (() => void) | undefined
  bringToLife.mockImplementation(() => new Promise<void>(resolve => { ready = resolve }))
  const { windows } = lay(here)
  await waitFor(() => expect(ready).toBeDefined())
  expect(windows()[0]?.dataset.open).toBeUndefined()
  expect(screen.getByText('그 그림')).toBeTruthy()
  await act(async () => { ready?.() })
  expect(windows()[0]?.dataset.open).toBeDefined()
})

it('opens a page when its draft comes to the front, and keeps it when another one does', () => {
  const { windows, comesToFront } = lay(here, { stands: false })
  expect(windows()).toHaveLength(0)
  comesToFront(true)
  expect(windows()).toHaveLength(1)
  const [window] = windows()
  comesToFront(false)
  expect(windows()).toHaveLength(1)
  expect(windows()[0]).toBe(window)
})

it('says why there is a picture and no page', async () => {
  const said = vi.spyOn(console, 'error').mockImplementation(() => undefined)
  lay(here, { page: undefined })
  expect(screen.getByRole('status').textContent).toContain('페이지가 이제 없어서')
  cleanup()

  bringToLife.mockRejectedValue(new Error('no such thing here'))
  const { windows } = lay(here)
  await waitFor(() => expect(screen.getByRole('status').textContent).toContain('열지 못해'))
  expect(windows()).toHaveLength(0)
  expect(screen.getByText('그 그림')).toBeTruthy()
  expect(said.mock.calls.filter(([first]) => String(first).includes('2번 could not be opened'))).toHaveLength(1)
  cleanup()

  const { retry } = lay({ kind: 'failed', say: '연결이 끊겼습니다.' })
  expect(screen.getByRole('status').textContent).toContain('연결이 끊겼습니다.')
  fireEvent.click(screen.getByRole('button', { name: '다시 가져오기' }))
  expect(retry).toHaveBeenCalledOnce()
})

it('lets no link and no form lead away, and leads to the places of the page on the page', () => {
  const page = new DOMParser().parseFromString(`<!DOCTYPE html><html><head></head><body>
    <a id="away" href="/orders">주문</a> <a id="named" href="https://example.com/" target="shop">가게</a>
    <a id="place" href="#hours" target="_blank">시간</a> <a id="nothing">곧</a>
    <svg><a id="drawn" href="/map"><rect /></a><a id="old" xlink:href="#hours"><rect /></a></svg>
    <form id="books" target="_self"><button id="asks" formtarget="_top">예약</button></form> <form id="finds"></form></body></html>`, 'text/html')
  keepHere(page)
  expect(page.head.firstElementChild?.outerHTML).toBe('<base target="_blank">')
  const link = (id: string) => {
    const element = page.getElementById(id)
    return [element?.getAttribute('href') ?? element?.getAttribute('xlink:href') ?? null, element?.getAttribute('target')]
  }
  // What a link says of itself stays, so that its look does, too.
  expect(link('away')).toEqual(['/orders', null])
  expect(link('named')).toEqual(['https://example.com/', '_blank'])
  expect(link('drawn')).toEqual(['/map', '_blank'])
  expect(link('place')).toEqual(['about:srcdoc#hours', '_self'])
  expect(link('old')).toEqual(['about:srcdoc#hours', '_self'])
  expect(link('nothing')).toEqual([null, null])
  expect(page.getElementById('books')?.getAttribute('target')).toBe('_blank')
  expect(page.getElementById('asks')?.getAttribute('formtarget')).toBe('_blank')
  expect(page.getElementById('finds')?.hasAttribute('target')).toBe(false)
})

it('goes on finding a link by the place that it leads to', () => {
  expect(findingPlaces('body:has(#hours:target) a[href="#hours"]')).toBe('body:has(#hours:target) a[href="about:srcdoc#hours"]')
  expect(findingPlaces('nav a[href^="#"]:hover')).toBe('nav a[href^="about:srcdoc#"]:hover')
  const same = 'a[href^="https:"], a[href$="#hours"], a[href*="#"], [data-tab="#hours"]'
  expect(findingPlaces(same)).toBe(same)
})

it('asks the person whether things may move, and answers the rest by the frame', () => {
  const phone = { dark: false, touched: true }
  expect(answered('(hover: hover) and (prefers-reduced-motion: reduce)', phone, true))
    .toBe('(max-width: 0px) and (prefers-reduced-motion: reduce)')
  expect(answered('(prefers-reduced-motion: reduce)', phone)).toBe('(max-width: 0px)')
})

it('has all of a window in view: drawn smaller where that is enough, and otherwise with fewer rows', () => {
  const desk = screenOf({ frame: '1440', width: 1440 })
  const phone = screenOf({ frame: '390', width: 390 })
  const poster = screenOf({ frame: '1080x1350', width: 1080 })
  /** How large the window is drawn on a stage of this size, and how many rows it has. */
  const drawn = (width: number, height: number, screen: Screen) => {
    const scale = scaleFor(width, screen.width, 'fit', wholeFor({ width, height }, screen))
    return [scale, windowOn({ width, height }, screen, scale).height]
  }
  // The clip has 88 pixels of each stage.
  expect(drawn(1440, 988, desk)).toEqual([1, 900])
  expect(drawn(1440, 763, desk)).toEqual([0.75, 900])
  expect(drawn(1440, 508, desk)).toEqual([0.7, 600])
  expect(drawn(720, 763, desk)).toEqual([0.5, 900])
  // On a telephone the page is as large as it is, for as long as its window has rows enough.
  expect(drawn(390, 588, phone)).toEqual([1, 500])
  expect(drawn(390, 408, phone)).toEqual([0.8, 400])
  // Lower than this the stage does not have room for all of it, and it does not get smaller either.
  expect(drawn(390, 368, phone)).toEqual([0.7, 400])
  expect(drawn(390, 200, phone)).toEqual([0.7, 400])
  // A poster is all there is of its page, and lies as its picture does.
  expect(drawn(1440, 508, poster)).toEqual([1, 1350])
  // Whoever asks for a size gets it.
  expect(scaleFor(1440, 1440, 2, 0.75)).toBe(2)
})

/** What a window of the pages on the stage below is, when nothing is said of it. */
const itsScreen = screenOf({ frame: '1000', width: 1000 })

/**
 * A stage with a question of 100 pixels above pages that are 1000 wide and 3000 high. They are drawn at half their size.
 * `drafts` tells of each whether it has a page to try out, or stays a picture.
 */
function onStage({ screen: first = itsScreen, drafts = ['page'], height = 688 }: {
  readonly screen?: Screen; readonly drafts?: readonly ('page' | 'picture')[]; readonly height?: number
} = {}) {
  // Two of them have room beside each other.
  const width = 500 * Math.min(2, drafts.length)
  vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(width)
  vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(width)
  vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(height)
  const head = vi.spyOn(HTMLElement.prototype, 'offsetTop', 'get').mockReturnValue(100)
  const pictured = drafts.includes('picture') ? 3000 : 0
  let now: Stand | undefined
  function Stage({ screen }: { screen: Screen }) {
    const stand = useStand({ count: drafts.length, page: 1000, tall: 3000, trying: { screen, pictured }, chosen: null })
    now = stand
    return html`
      <div ref=${stand.stage} onScroll=${stand.onScroll}>
        <div className="db-lying">
          ${drafts.map((kind, index) => html`
            <div key=${index} className="db-pane"><div className="db-sheet" data-kind=${kind}>
              ${kind === 'page' && stand.tried !== null && html`<div className="db-tried"><iframe title="페이지" /></div>`}
            </div></div>`)}
        </div>
      </div>`
  }
  const { container, rerender } = render(html`<${Stage} screen=${first} />`)
  const stage = container.firstElementChild!
  // A window sticks to the upper edge of the stage, and a picture goes up with it.
  for (const picture of container.querySelectorAll<HTMLElement>('[data-kind="picture"]')) {
    vi.spyOn(picture, 'getBoundingClientRect').mockImplementation(() => new DOMRect(0, picture.offsetTop - stage.scrollTop))
  }
  return {
    stage, head,
    scroll(to: number) { stage.scrollTop = to; fireEvent.scroll(stage) },
    turnTo: (screen: Screen) => rerender(html`<${Stage} screen=${screen} />`),
    toggle: () => act(() => now?.toggleTry()),
    bring: (draft: number) => act(() => now?.bring(draft)),
    standing: () => now?.standing,
    from: () => now?.tried?.from,
    /** The page of a draft is there, and is scrolled in its window. */
    scrollPage(scrollY: number, draft = 0) {
      const window = container.querySelectorAll('.db-pane')[draft]!.querySelector('iframe')!
      window.dataset.open = 'true'
      Object.defineProperty(window, 'contentDocument', { value: { defaultView: { scrollY } } })
    },
  }
}

it('opens the pages where the person is, and brings the pictures back where the windows were', () => {
  const { stage, scroll, toggle, from, scrollPage } = onStage()
  scroll(700)
  toggle()
  // The page is drawn at half its size.
  expect(from()).toBeCloseTo(1200)
  expect(stage.scrollTop).toBe(100)

  scrollPage(1500)
  toggle()
  expect(from()).toBeUndefined()
  expect(stage.scrollTop).toBe(850)

  // At the top of the page the question comes back, too.
  scroll(0)
  toggle()
  expect(from()).toBe(0)
  scrollPage(0)
  toggle()
  expect(stage.scrollTop).toBe(0)
})

it('leaves whoever changes their mind before a page is there where they were', () => {
  const { stage, scroll, toggle } = onStage()
  scroll(700)
  toggle()
  toggle()
  expect(stage.scrollTop).toBe(700)
})

it('shows all of the window that another frame has, wherever the stage was', () => {
  const { stage, scroll, toggle, turnTo } = onStage()
  toggle()
  // A low window leaves room for a part of the question.
  scroll(30)
  turnTo({ ...itsScreen, height: 700 })
  expect(stage.scrollTop).toBe(100)
})

it('shows all of the window when the question gets shorter, as it does while somebody writes on a telephone', () => {
  const { stage, head, scroll, toggle, turnTo } = onStage()
  toggle()
  scroll(100)
  head.mockReturnValue(40)
  turnTo({ ...itsScreen, height: 700 })
  expect(stage.scrollTop).toBe(40)
})

it('leaves what is a picture beside a window where the person was, and comes back to where either of them went', () => {
  const { stage, scroll, toggle, from, scrollPage } = onStage({ drafts: ['picture', 'page'] })
  scroll(700)
  toggle()
  expect(from()).toBeCloseTo(1200)
  expect(stage.scrollTop).toBe(700)

  // The person goes on along the picture, and then in the window.
  scrollPage(1200, 1)
  scroll(900)
  toggle()
  expect(stage.scrollTop).toBe(900)
  toggle()
  scrollPage(2400, 1)
  toggle()
  expect(stage.scrollTop).toBe(1300)
})

it('begins at the upper edge of a window that the stage has no room for, and brings the pictures back all the same', () => {
  const { stage, scroll, toggle } = onStage({ drafts: ['picture', 'page'], height: 200 })
  scroll(700)
  toggle()
  expect(stage.scrollTop).toBe(100)
  toggle()
  expect(stage.scrollTop).toBe(700)
})

it('reads the windows that stand, in whatever places they do', () => {
  const { stage, toggle, bring, standing, scrollPage } = onStage({ drafts: ['page', 'page', 'page'] })
  bring(2)
  expect(standing()).toEqual([0, 2])
  toggle()
  scrollPage(400, 0)
  // This one went to the back with all that was done in it.
  scrollPage(2600, 1)
  scrollPage(900, 2)
  toggle()
  expect(stage.scrollTop).toBe(550)
})

it('opens a poster where its picture lies, from its first row', () => {
  const { stage, scroll, toggle, from } = onStage({ screen: screenOf({ frame: '1000x3000', width: 1000 }) })
  scroll(700)
  toggle()
  expect(from()).toBe(0)
  expect(stage.scrollTop).toBe(700)
  toggle()
  expect(stage.scrollTop).toBe(700)
})

const shots = (fill: string): readonly Shot[] =>
  [{ frame: '390', width: 390, height: 900, picture: fill.repeat(64), glance: fill.repeat(64) }]

/** The screen of one draft of a design. */
async function openDraft(draft: number, design: Pick<KeptDesign, 'drafts' | 'pins'>) {
  const board = `try-${count += 1}`
  const studio = designStudio({
    installation: board,
    designs: [{ design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'], rounds: [], ...design }],
  })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    return isLaneAddonsRelayUrl(url) ? Response.json(studio.addons()) : await studio.fetch(url, init) ?? Response.json({})
  }) as typeof fetch
  authSession.value = makeSignedInSession()
  resetRouterForTests(designDraftLink(board, 'slow-bread', draft))
  render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
  await screen.findByRole('button', { name: '그림에 말 남기기' })
}
const press = (name: string) => { fireEvent.click(screen.getByRole('button', { name })) }

it('lets the pins rest while the drafts are tried out, and lays no two windows on each other', async () => {
  vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(390)
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 390, 900))
  await openDraft(2, {
    drafts: [aDraft(2, shots('2'), { from: 1, page: 'b'.repeat(64) }), aDraft(1, shots('1'), { page: 'a'.repeat(64) })],
    pins: [{ id: 1, draft: 2, frame: '390', picture: '2'.repeat(64), x: 20, y: 40, say: '더 크게', at: 1_798_000_000 }],
  })
  /** What there is to do with a picture, and with two of them that lie on each other. */
  const there = () => ({
    pin: screen.queryByRole('button', { name: '남긴 말: 더 크게' }) !== null,
    cushion: screen.queryByRole('button', { name: '그림에 말 남기기' }) !== null,
    hiding: screen.queryByRole('button', { name: '핀 숨기기' }) !== null,
    curtain: screen.queryByRole('group', { name: '겹쳐 비교 조절' }) !== null,
  })
  const all = { pin: true, cushion: true, hiding: true, curtain: true }
  await screen.findByRole('button', { name: '남긴 말: 더 크게' })
  press('겹쳐 비교')
  expect(there()).toEqual(all)
  press('써 보기')
  expect(there()).toEqual({ pin: false, cushion: false, hiding: false, curtain: false })
  press('그림으로')
  expect(there()).toEqual(all)

  // Whoever wants them on each other wants the pictures.
  press('써 보기')
  press('겹쳐 비교')
  expect(there()).toEqual(all)

  // Nobody loses a word that is being written on a picture.
  press('그림에 말 남기기')
  expect(screen.getByRole<HTMLButtonElement>('button', { name: '써 보기' }).disabled).toBe(true)
})

it('has nothing to try out where no draft has a page', async () => {
  await openDraft(1, { drafts: [aDraft(1, shots('1'))] })
  expect(screen.queryByRole('button', { name: '써 보기' })).toBeNull()
})
