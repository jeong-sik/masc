// What a person lets go of on the board begins a design, and so does a screen of masc that they take. What cannot be read
// is not sent, and says why.

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { bumpSessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { designBoardPath, designDraftLink, ROUTE } from '../../routes/paths'
import { isDesignBoard, navigate, resetRouterForTests, type ResolvedRoute } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, designStudio, type Between, type KeptDesign } from '../../test-support/design-worker'
import { isKeepersRosterGqlUrl, makeKeepersRosterGqlEnvelope } from '../../test-support/keepers-graphql'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { DesignBoard } from './design-board'

const { takePage } = vi.hoisted(() => ({ takePage: vi.fn<(give: (file: Blob) => void) => Promise<void>>() }))
vi.mock('../../../../addons/design-studio/skills/design-studio/scripts/take-page.js?function', () => ({ default: takePage }))

const bread: KeptDesign = {
  design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'], drafts: [aDraft(1, [])], rounds: [],
}
const file = (name: string, text: string | Uint8Array<ArrayBuffer>, type = '') => new File([text], name, { type })
const house = file('house.html', '<!doctype html><style>h1 { color: #b3261e }</style><h1>느린빵</h1>')

let installation: string
let serial = 0
let studio: ReturnType<typeof designStudio>
/** What the worker was given to read, and what a test answers to that instead of it. */
let sent: Record<string, unknown>[]
let instead: () => ReturnType<Between>

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  installation = `bring-${serial += 1}`
  sent = []
  instead = () => undefined
  studio = designStudio({
    installation, designs: [bread],
    between: (_, body) => {
      const action = isRecord(body.arguments) ? body.arguments.action : undefined
      if (!isRecord(action) || action.kind !== 'import') return undefined
      sent.push(action)
      return instead()
    },
  })
  authSession.value = makeSignedInSession()
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) return Response.json(studio.addons())
    if (isKeepersRosterGqlUrl(url, init)) return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'bakery' }] }))
    return await studio.fetch(url, init) ?? Response.json({})
  }))
})

afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
})

/** As in the app, another address has another screen. */
const Somewhere = ({ route }: { route: ResolvedRoute }) => isDesignBoard(route)
  ? html`<${DesignBoard} route=${route} installationId=${installation} />`
  : html`<main>${route.path}</main>`

async function open() {
  resetRouterForTests(designBoardPath(installation))
  render(html`<${RoutedScreen} screen=${Somewhere} />`)
  await screen.findByRole('heading', { name: '디자인' })
}
const drop = (...files: File[]) =>
  fireEvent.drop(screen.getByRole('heading', { name: '볼 것' }), { dataTransfer: { files } })
const press = async (name: string) => { fireEvent.click(await screen.findByRole('button', { name })) }
const begun = () => screen.findByRole('link', { name: '시안 1 보기' })
const reading = async () => Response.json({ status: 'confirmed', result: { state: 'reading' } })

it('begins a design with a page and the style sheet that lies beside it, and shows its picture when it is done', async () => {
  await open()
  drop(
    file('look.css', 'h1 { color: #b3261e }'),
    file('house.html', '<!doctype html><link rel="stylesheet" href="./house_files/look.css?v=2" media="screen"><h1>느린빵</h1>'),
  )
  expect((await begun()).getAttribute('href')).toBe(`#${designDraftLink(installation, 'house', 1)}`)
  expect(sent).toHaveLength(1)
  expect(sent[0]).toMatchObject({ from: 'page', called: 'house', brief: 'house.html' })
  const page = new DOMParser().parseFromString(String(sent[0]?.text), 'text/html')
  expect(page.querySelector('style[media="screen"]')?.textContent).toBe('h1 { color: #b3261e }')
  expect(page.querySelector('link')).toBeNull()
  expect(screen.getByRole<HTMLSelectElement>('combobox', { name: '디자인' }).value).toBe('house')
  expect(screen.getByLabelText('수정할 내용')).toBeTruthy()

  expect(screen.getByText('그리는 중입니다.')).toBeTruthy()
  studio.designs[0]!.drafts = [aDraft(1, [], { who: 'operator' })]
  await waitFor(() => expect(screen.queryByText('그리는 중입니다.')).toBeNull())
})

it('goes on with a large page while the person is away, and asks for the same until it is there', async () => {
  instead = reading
  await open()
  drop(house)
  await screen.findByText(/시안으로 옮기고 있습니다/)
  cleanup()
  await open()
  await screen.findByText(/시안으로 옮기고 있습니다/)
  await waitFor(() => expect(sent.length).toBeGreaterThan(1))
  instead = () => undefined
  await begun()
  for (const one of sent) expect(one).toEqual(sent[0])
  expect(studio.designs.map(({ design }) => design)).toEqual(['house', 'slow-bread'])
})

it('tells whoever comes back why it was refused meanwhile', async () => {
  instead = reading
  await open()
  drop(house)
  await screen.findByText(/시안으로 옮기고 있습니다/)
  cleanup()
  const before = sent.length
  instead = async () => Response.json({ status: 'failed_before_effect', result: { code: 'invalid', message: '색을 찾지 못했습니다.' } })
  await waitFor(() => expect(sent.length).toBeGreaterThan(before))
  await open()
  expect((await screen.findByRole('alert')).textContent).toContain('색을 찾지 못했습니다.')
})

it('leaves the person at the design that they turned to meanwhile, and has the new one ready', async () => {
  instead = reading
  await open()
  drop(house)
  await screen.findByText(/시안으로 옮기고 있습니다/)
  const picker = screen.getByRole<HTMLSelectElement>('combobox', { name: '디자인' })
  fireEvent.change(picker, { target: { value: 'slow-bread' } })
  instead = () => undefined
  const choose = await screen.findByRole('button', { name: 'house 고르기' })
  expect(picker.value).toBe('slow-bread')
  fireEvent.click(choose)
  expect((await begun()).getAttribute('href')).toBe(`#${designDraftLink(installation, 'house', 1)}`)
})

it('sends the same once more when no answer came', async () => {
  instead = () => Promise.reject(new TypeError('Failed to fetch'))
  await open()
  drop(house)
  await screen.findByRole('button', { name: '다시 가져오기' })
  instead = () => undefined
  await press('다시 가져오기')
  await begun()
  expect(sent).toHaveLength(2)
  expect(sent[1]).toEqual(sent[0])
})

it('names the style sheets beside a page that did not come with it', async () => {
  await open()
  drop(file('house.html', '<style>h1 { color: #b3261e }</style><link rel="stylesheet" href="more.css">'
    + '<link rel="stylesheet" href="https://fonts.example.org/letters.css"><h1>느린빵</h1>'))
  await begun()
  expect(screen.getByText(/more\.css/).textContent).not.toContain('letters.css')
})

it.each<[string, readonly File[], RegExp]>([
  ['a page that has all of its styles in another file', [file('house.html', '<link rel="stylesheet" href="look.css"><h1>느린빵</h1>')], /look\.css/],
  ['two pages', [house, file('shop.html', '<h1>가게</h1>')], /하나씩/],
  ['a picture', [file('house.png', 'a picture', 'image/png')], /참고 화면/],
  ['more than the studio reads', [file('house.html', ' '.repeat(1024 * 1024 + 1))], /MiB/],
  ['letters in another code', [file('house.html', new Uint8Array([0xb0, 0xa1]))], /UTF-8/],
])('says why it does not take %s, and sends nothing', async (_, files, why) => {
  await open()
  drop(...files)
  expect((await screen.findByRole('alert')).textContent).toMatch(why)
  expect(sent).toEqual([])
})

it('leaves a picture to the place for references that it was dropped on', async () => {
  await open()
  await press('새 디자인 요청')
  await press('참고 화면 붙이기')
  const files = [file('house.png', 'a picture', 'image/png')]
  fireEvent.drop(screen.getByRole('group', { name: '참고 화면 가져오기' }), { dataTransfer: { files } })
  await screen.findByText('house.png')
  expect(screen.queryByRole('alert')).toBeNull()
  expect(screen.getByRole('button', { name: '새 화면' }).getAttribute('aria-pressed')).toBe('true')
})

async function goTo(path: string) {
  await open()
  await press('새 디자인 요청')
  await press('기존 시안 변경')
  fireEvent.change(await screen.findByRole('combobox', { name: 'masc 화면' }), { target: { value: path } })
  await screen.findByText(path)
}

it('takes the screen that the person walked on to, without the bar, and comes back with it as a first draft', async () => {
  let before = ''
  takePage.mockImplementation(async (give) => {
    before = document.body.textContent ?? ''
    await Promise.resolve()
    give(new Blob(['<h1>이번 주 목표</h1>'], { type: 'text/html' }))
  })
  await goTo(ROUTE.workInbox)
  act(() => { navigate(ROUTE.workGoals) })
  await press('이 화면 가져오기')
  expect((await begun()).getAttribute('href')).toBe(`#${designDraftLink(installation, 'work-goals', 1)}`)
  expect(before).toBe(ROUTE.workGoals)
  expect(sent).toHaveLength(1)
  expect(sent[0]).toMatchObject({ from: 'page', text: '<h1>이번 주 목표</h1>', frames: [String(window.innerWidth)] })
  expect(screen.queryByRole('button', { name: '이 화면 가져오기' })).toBeNull()
})

it('says why at the board when a screen could not be taken', async () => {
  takePage.mockRejectedValue(new Error('a sheet went away'))
  await goTo(ROUTE.workInbox)
  await press('이 화면 가져오기')
  expect((await screen.findByRole('alert')).textContent).toMatch(/다시 가져와/)
  expect(sent).toEqual([])
})

it.each([
  ['the person is back at the board', () => { navigate(designBoardPath(installation)) }],
  ['somebody else has signed in', () => { bumpSessionEpoch() }],
])('takes the bar away when %s', async (_, happen) => {
  await goTo(ROUTE.workInbox)
  await screen.findByRole('button', { name: '이 화면 가져오기' })
  act(happen)
  await waitFor(() => expect(screen.queryByRole('button', { name: '이 화면 가져오기' })).toBeNull())
})
