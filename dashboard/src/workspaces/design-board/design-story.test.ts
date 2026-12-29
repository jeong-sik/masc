// The story of a design shows what the studio keeps of it, as it was at the time.

import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designBoardPath, designDraftLink, designQuestionLink, designStoryLink } from '../../routes/paths'
import { navigate, resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, sha256, type Between, type KeptDesign, type KeptFile } from '../../test-support/design-worker'
import { isKeepersRosterGqlUrl, makeKeepersRosterGqlEnvelope } from '../../test-support/keepers-graphql'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import type { Shot } from './design-answers'
import { DesignBoard } from './design-board'

const originalFetch = globalThis.fetch
const START = 1_798_000_000
const shot = (n: number): readonly Shot[] =>
  [{ frame: '390', width: 390, height: 900, picture: String(n).repeat(64), glance: String(n).repeat(64) }]

let board: string
let count = 0
let bread: KeptDesign
let between: Between
const files = new Map<string, KeptFile>()
const keepers = [{ name: 'bakery' }, { name: 'flour' }, { name: 'minas-own', ownership: { kind: 'person', owner_account_id: 'acct-mina' } }]

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `story-${count += 1}`
  files.clear()
  between = () => undefined
  bread = {
    design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'],
    drafts: [aDraft(2, shot(2), { from: 1, at: START + 60 }), aDraft(1, shot(1), { at: START })], rounds: [],
  }
  const studio = designStudio({ designs: [bread], files, installation: board, piece: 40, between: (path, body) => between(path, body) })
  const reply = (body: unknown) => new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) return reply(studio.addons())
    if (isKeepersRosterGqlUrl(url, init)) return reply(makeKeepersRosterGqlEnvelope({ keepers }))
    return await studio.fetch(url, init) ?? reply({})
  }) as typeof fetch
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  localStorage.clear()
  vi.restoreAllMocks()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  globalThis.fetch = originalFetch
})

function openAt(link: string) {
  resetRouterForTests(link)
  return render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
}
async function openStory(): Promise<HTMLElement> {
  openAt(designStoryLink(board, 'slow-bread'))
  await screen.findByRole('heading', { name: '시안 1' })
  return screen.getByRole('list', { name: '내력, 새것부터' })
}
const openQuestion = () => openAt(designQuestionLink(board, { design: 'slow-bread', round: 1 }))
const press = async (name: string) => { fireEvent.click(await screen.findByRole('button', { name })) }

it('says of a release who had chosen its draft when it went out, whatever was chosen later', async () => {
  bread.releases = [{ version: '1.0.0', draft: 2, kind: 'first', at: START + 90, who: 'bakery', chosen: null, tar: 'a'.repeat(64), bytes: 10 }]
  bread.rounds = [aRound('slow-bread', 1, { 1: shot(1), 2: shot(2) }, [2, 1], {
    at: START + 120, answer: { answer: 'this', draft: 2, because: ['colour'], words: '이 색으로 합시다', who: 'mina', at: START + 180 },
  })]
  const story = await openStory()

  expect(Array.from(story.children, item => item.querySelector('h2, strong')?.textContent))
    .toEqual(['어느 쪽이 가게 앞 같으세요?', '1.0.0', '시안 2', '시안 1'])
  expect(story.children[0]?.textContent).toContain('이 색으로 합시다')
  expect(story.children[1]?.textContent).toContain('고른 사람 없음')
  const target = `#${designDraftLink(board, 'slow-bread', 2)}`
  expect(screen.getByRole('link', { name: '시안 2 비교' }).getAttribute('href')).toBe(target)
  cleanup()
  openQuestion()
  // The first position in this round was draft 2, which was also exported.
  expect((await screen.findByRole('link', { name: '고른 시안 열기' })).getAttribute('href')).toBe(target)
})

it('tells a person their own choice from that of another account', async () => {
  const mine = makeSignedInSession().accountId
  const another = '0123456789abcdef0123456789abcdef'
  const took = (who: string, at: number) => ({ answer: 'this' as const, draft: 2, because: [], words: '', who, at })
  bread.rounds = [
    aRound('slow-bread', 2, { 2: shot(2) }, [2], { at: START + 120, answer: took(another, START + 130) }),
    aRound('slow-bread', 1, { 1: shot(1), 2: shot(2) }, [2, 1], { at: START + 70, answer: took(mine, START + 80) }),
  ]
  bread.releases = [{
    version: '1.0.0', draft: 2, kind: 'first', at: START + 90, who: 'bakery',
    chosen: { who: mine, round: 1, at: START + 80 }, tar: 'a'.repeat(64), bytes: 10,
  }]
  const [second, release, first] = Array.from((await openStory()).children, item => item.textContent)

  expect(first).toContain('나 · ')
  expect(release).toContain('고른 사람: 나 · ')
  expect(second).toContain('사용자 01234567')
  expect(second).not.toContain(another)
})

it('compares independent drafts by their pictures even when two releases used the same draft', async () => {
  vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(808)
  vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(800)
  const first = { version: '1.0.0', draft: 2, kind: 'first', at: START + 90, who: 'bakery', chosen: null, tar: 'a'.repeat(64), bytes: 10 }
  bread.releases = [{ ...first, version: '1.0.1', at: START + 100, tar: 'b'.repeat(64) }, first]
  bread.pins = [{ id: 7, draft: 2, frame: '390', x: 12, y: 14, say: '이 위치', at: START + 80 }]
  openAt(designDraftLink(board, 'slow-bread', 1))
  const compare = await screen.findByRole('combobox', { name: '비교할 버전' })
  expect(screen.getAllByRole('figure')).toHaveLength(1)
  const option = screen.getByRole<HTMLOptionElement>('option', { name: /1\.0\.1.*1\.0\.0/ })
  fireEvent.change(compare, { target: { value: option.value } })
  const pin = await screen.findByRole('button', { name: '남긴 말: 이 위치' })
  expect(pin.closest('figure')?.dataset.draft).toBe('2')
  expect(screen.getAllByRole('figure').map(pane => pane.dataset.draft)).toEqual(['2', '1'])
  fireEvent.change(screen.getByRole('combobox'), { target: { value: '' } })
  expect(screen.getAllByRole('figure').map(pane => pane.dataset.draft)).toEqual(['1'])
  expect(bread.pins).toHaveLength(1)
  expect(bread.rounds).toHaveLength(0)
})

it('shows only remarks confirmed by the studio in the story', async () => {
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 390, 900))
  bread.rounds = [aRound('slow-bread', 1, { 1: shot(1), 2: shot(2) }, [2, 1])]
  bread.pins = [{ id: 1, draft: 2, frame: '390', x: 10, y: 20, say: '스튜디오가 받은 말', on: '받음', at: START }]
  between = (_, body) => (JSON.stringify(body).includes('"kind":"pin"') ? Promise.reject(new TypeError('Failed to fetch')) : undefined)
  openQuestion()
  await press('그림에 말 남기기')
  await press('빼 주세요')
  await press('남긴 말: 빼 주세요')
  await screen.findByText(/아직 남기지 못했습니다/)
  cleanup()

  const story = await openStory()
  expect(story.textContent).toContain('스튜디오가 받은 말')
  expect(story.textContent).not.toContain('빼 주세요')
})

it('names the Keeper whose words lie on a draft', async () => {
  const place = { draft: 2, frame: '390', x: 10, y: 20 }
  bread.pins = [
    { ...place, id: 2, say: '가격이 먼저 보입니다', who: 'flour', at: START + 80 },
    { ...place, id: 1, say: '더 크게', at: START + 70 },
  ]
  await openStory()
  const [ofKeeper, ofPerson] = [/가격이 먼저 보입니다/, /더 크게/].map(name => screen.getByRole('link', { name }))
  expect(ofKeeper?.textContent).toContain('flour')
  expect(ofPerson?.textContent).not.toContain('flour')
})

it('keeps only a visited history and picks up new branches on returning to it', async () => {
  const draft = designDraftLink(board, bread.design, 2)
  const history = designStoryLink(board, bread.design)
  openAt(draft)
  await screen.findByRole('link', { name: '내력으로 돌아가기' })
  expect(document.querySelector('.db-story')).toBeNull()
  act(() => { navigate(history) })
  const card = await screen.findByRole('link', { name: '시안 2 보기' })
  const list = screen.getByRole('list', { name: '내력, 새것부터' })
  act(() => { navigate(draft) })
  await screen.findByRole('link', { name: '내력으로 돌아가기' })
  expect(screen.queryByRole('link', { name: '시안 2 보기' })).toBeNull()
  expect(card.isConnected).toBe(true)
  bread.drafts = [aDraft(3, shot(3), { from: 1, at: START + 120 }), ...bread.drafts]
  act(() => { navigate(history) })
  const sibling = await within(list).findByRole('link', { name: '형제 시안 3 비교' })
  expect(sibling.getAttribute('href')).toBe('#' + designDraftLink(board, bread.design, 2, { compare: 3 }))
  expect(screen.getByRole('link', { name: '시안 2 보기' })).toBe(card)
  act(() => { navigate(designBoardPath(board)) })
  expect(list.isConnected).toBe(false)
})

it.each([
  { code: 'missing', status: 200, retainsCards: false },
  { code: 'forbidden', status: 403, retainsCards: false },
  { code: 'unavailable', status: 200, retainsCards: true },
  { code: 'network', status: 0, retainsCards: true },
])('refreshes retained history after a $code reading', async ({ code, status, retainsCards }) => {
  bread.pins = [{ id: 1, draft: 2, frame: '390', x: 10, y: 20, say: '가격이 먼저 보입니다', at: START + 80 }]
  const list = await openStory()
  const card = screen.getByRole('link', { name: '시안 2 보기' })
  const note = within(list).getByRole('link', { name: /가격이 먼저 보입니다/ })
  act(() => { navigate(designDraftLink(board, bread.design, 2)) })
  await screen.findByRole('link', { name: '내력으로 돌아가기' })
  between = (path, body) => {
    if (path !== '/api/v1/lane-addons/operator') return undefined
    const { action } = body.arguments as { action?: { kind?: string } }
    if (action?.kind !== 'design') return undefined
    if (code === 'network') return Promise.reject(new TypeError('Failed to fetch'))
    const response = status === 403 ? { error: 'operator credential required' }
      : { status: 'failed_before_effect', result: { code, message: '내력을 읽을 수 없습니다.' } }
    return Promise.resolve(new Response(JSON.stringify(response), {
      status, headers: { 'Content-Type': 'application/json' },
    }))
  }
  act(() => { navigate(designStoryLink(board, bread.design)) })
  await screen.findByRole('alert')
  expect(card.isConnected).toBe(retainsCards)
  expect(note.isConnected).toBe(retainsCards)
  if (!retainsCards) expect(within(list).queryAllByRole('link')).toHaveLength(0)
  if (status === 403) return

  between = () => undefined
  await press('다시 읽기')
  await waitFor(() => expect(screen.queryByRole('alert')).toBeNull())
  const latest = await within(list).findByRole('link', { name: '시안 2 보기' })
  expect(latest === card).toBe(retainsCards)
})

it('says of a question that the answer was handed in, until the studio has it', async () => {
  bread.rounds = [aRound('slow-bread', 1, { 1: shot(1), 2: shot(2) }, [2, 1])]
  openQuestion()
  await press('1번, 이것')
  await press('맡기기')
  await screen.findByText('1번, 이것')
  cleanup()

  const story = await openStory()
  expect(story.textContent).toContain('답을 맡겼습니다.')
  expect(screen.queryByRole('link', { name: '고르러 가기' })).toBeNull()
})

it('has what was said of a draft at the same place of the one that was made from it', async () => {
  vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(808)
  vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(800)
  bread.pins = [{ id: 1, draft: 1, frame: '390', x: 120, y: 340, say: '더 크게', at: START + 30 }]
  openAt(designDraftLink(board, 'slow-bread', 2))

  const word = await screen.findByRole('button', { name: /^앞 시안에 남긴 말: 더 크게/ })
  expect(word.closest('figure')?.getAttribute('aria-label')).toBe('시안 2')
  expect([word.style.left, word.style.top]).toEqual(['120px', '340px'])
})

it('takes to the next draft only the words that the studio has', async () => {
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 390, 900))
  between = (_, body) => (JSON.stringify(body).includes('빼 주세요')
    ? Promise.resolve(Response.json({ status: 'failed_before_effect', result: { code: 'refused', message: '여기에는 남길 수 없습니다.' } }))
    : undefined)
  openAt(designDraftLink(board, 'slow-bread', 1))
  for (const say of ['빼 주세요', '더 크게']) {
    await press('그림에 말 남기기')
    await press(say)
    await screen.findByRole('button', { name: `남긴 말: ${say}` })
  }
  await press('남긴 말: 빼 주세요')
  await screen.findByText(/여기에는 남길 수 없습니다/)
  cleanup()

  openAt(designDraftLink(board, 'slow-bread', 2))
  await screen.findByRole('button', { name: /^앞 시안에 남긴 말: 더 크게/ })
  expect(screen.queryByRole('button', { name: /^앞 시안에 남긴 말: 빼 주세요/ })).toBeNull()
  expect(screen.getByRole('button', { name: '남긴 말: 빼 주세요' }).dataset.way).toBe('refused')
})

it('saves a release under its name when all of its bytes are here', async () => {
  const bytes = Uint8Array.from({ length: 100 }, (_, index) => index)
  const tar = await sha256(bytes)
  files.set(tar, { type: 'application/x-tar', bytes })
  bread.releases = [{ version: '1.0.0', draft: 2, kind: 'first', at: START + 90, who: 'bakery', chosen: null, tar, bytes: bytes.length }]
  const kept: Blob[] = []
  const saved: string[] = []
  vi.spyOn(URL, 'createObjectURL').mockImplementation((file) => { kept.push(file as Blob); return 'blob:release' })
  vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) { saved.push(this.download) })
  await openStory()
  fireEvent.click(screen.getByRole('button', { name: '전체 내려받기' }))

  await waitFor(() => expect(saved).toEqual(['slow-bread-1.0.0.tar']))
  expect([...new Uint8Array(await kept[0]!.arrayBuffer())]).toEqual([...bytes])
  act(() => { navigate(designDraftLink(board, bread.design, 2)) })
  await screen.findByRole('link', { name: '내력으로 돌아가기' })
  act(() => { navigate(designStoryLink(board, bread.design)) })
  await screen.findByRole('link', { name: '전체 내려받기' })
  expect(saved).toHaveLength(1)
})

const markup = '<img src="https://example.org/tracker" alt="불러오지 않음"><h1>새벽 vs 노을</h1>'
async function publish(version: string, draft: number, title: string) {
  const html = new TextEncoder().encode(title)
  const binary = Uint8Array.of(0, 255, 2)
  const bytes = Uint8Array.of(9, ...html, 0, ...binary, 0)
  const tar = await sha256(bytes)
  const entries = [
    { path: 'components/Title.html', from: 1, bytes: html.length, sha: await sha256(html), text: true },
    { path: 'icon.png', from: html.length + 2, bytes: binary.length, sha: await sha256(binary), text: false },
  ]
  files.set(tar, { type: 'application/x-tar', bytes, entries })
  const release = { version, draft, kind: draft === 1 ? 'first' : 'patch', at: START + 90 + draft, who: 'bakery', chosen: null, tar, bytes: bytes.length }
  bread.releases = [release, ...(bread.releases ?? [])]
  return { tar, bytes, binary }
}

async function openFiles() {
  const old = await publish('1.0.0', 1, markup)
  await openStory()
  openVersion('1.0.0')
  const dialog = within(await screen.findByRole('dialog', { name: '1.0.0 파일' }))
  const select = await dialog.findByRole('combobox', { name: '파일 선택' })
  const choose = (value: string) => fireEvent.change(select, { target: { value } })
  return { ...old, dialog, choose }
}

function openVersion(name: string) {
  const release = screen.getByRole('heading', { name }).closest('li')
  if (!release) throw new Error('Missing release in design history')
  fireEvent.click(within(release).getByRole('button', { name: '파일 보기' }))
}

it('shows multipart markup as text, saves binary bytes on their own and retires both links', async () => {
  const blobs: Blob[] = []
  vi.spyOn(URL, 'createObjectURL').mockImplementation(file => 'blob:file' + blobs.push(file as Blob))
  const revoke = vi.spyOn(URL, 'revokeObjectURL')
  const { dialog, choose, binary } = await openFiles()
  expect(blobs).toHaveLength(0)
  choose('components/Title.html')
  expect((await dialog.findByRole('link')).getAttribute('download')).toBe('Title.html')
  expect(dialog.getByText(markup).textContent).toBe(markup)
  expect(dialog.queryByRole('img')).toBeNull()
  choose('icon.png')
  expect((await dialog.findByRole('link')).getAttribute('download')).toBe('icon.png')
  expect(dialog.queryByText(markup)).toBeNull()
  expect(revoke).toHaveBeenCalledWith('blob:file1')
  expect([...new Uint8Array(await blobs[1]!.arrayBuffer())]).toEqual([...binary])
  fireEvent.click(dialog.getByRole('button', { name: '닫기' }))
  expect(revoke).toHaveBeenCalledWith('blob:file2')
})

function pauseFirstPiece(tar: string) {
  let resume: (() => void) | undefined
  between = (path, body) => {
    if (path !== '/api/v1/lane-addons/operator') return
    const { action } = body.arguments as { action: { of?: readonly { sha: string; from: number }[] } }
    if (!action.of?.some(({ sha, from }) => sha === tar && from === 1)) return
    return new Promise(resolve => { resume = () => resolve(undefined) })
  }
  return async () => {
    await waitFor(() => expect(resume).toBeDefined())
    if (!resume) throw new Error('The file was not requested')
    return resume
  }
}

it('keeps the same path in another release independent of a late reply after closing', async () => {
  const latest = '<h1>새 일정</h1>'
  await publish('1.0.1', 2, latest)
  const { dialog, choose, tar } = await openFiles()
  const paused = pauseFirstPiece(tar)
  const make = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:file')
  choose('components/Title.html')
  const resume = await paused()
  fireEvent.click(dialog.getByRole('button', { name: '닫기' }))
  openVersion('1.0.1')
  const next = within(await screen.findByRole('dialog', { name: '1.0.1 파일' }))
  resume()
  fireEvent.change(await next.findByRole('combobox'), { target: { value: 'components/Title.html' } })
  await next.findByRole('link')
  expect(next.getByText(latest).textContent).toBe(latest)
  expect(make).toHaveBeenCalledTimes(1)
  expect(await (make.mock.calls[0]![0] as Blob).text()).toBe(latest)
})

it('discards a superseded read and refuses changed contents before showing a link', async () => {
  const { dialog, choose, bytes, tar } = await openFiles()
  const paused = pauseFirstPiece(tar)
  const make = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:file')
  choose('components/Title.html')
  const resume = await paused()
  bytes[bytes.length - 2] = 9
  choose('icon.png')
  resume()
  await dialog.findByRole('alert')
  expect(dialog.queryByRole('link')).toBeNull()
  expect(make).not.toHaveBeenCalled()
  bytes[bytes.length - 2] = 2
  fireEvent.click(dialog.getByRole('button', { name: '다시 읽기' }))
  expect((await dialog.findByRole('link')).getAttribute('download')).toBe('icon.png')
})

it('lets another Keeper in, and out again, and names no personal one', async () => {
  await openStory()
  fireEvent.click(screen.getByRole('button', { name: 'Keeper 들이기' }))
  const flour = await screen.findByRole('button', { name: 'flour' })
  expect(screen.queryByText('minas-own')).toBeNull()
  fireEvent.click(flour)
  await waitFor(() => expect(bread.readers).toEqual(['flour']))

  const out = await screen.findByRole('button', { name: 'flour 빼기' })
  await waitFor(() => expect(out.closest('li')?.dataset.way).toBeUndefined())
  fireEvent.click(out)
  await waitFor(() => expect(bread.readers).toEqual([]))
})
