// 「코드 받기」 hands over a draft as code: what each kind of it needs, the lines to write, and every file to read.

import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import { designDraftLink, designStoryLink } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, designStudio, sha256, type Between, type KeptDesign, type KeptFile } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import type { Release, Shot, Start } from './design-answers'
import { DesignBoard } from './design-board'
import { openLine } from './design-line'
import { codeOf } from './design-release-content'
import { LOOKS_AGAIN_MS } from './design-store'

const originalFetch = globalThis.fetch
const START = 1_798_000_000
const shot = (n: number): readonly Shot[] =>
  [{ frame: '390', width: 390, height: 900, picture: String(n).repeat(64), glance: String(n).repeat(64) }]

let board: string
let count = 0
let bread: KeptDesign
let between: Between
let pack: () => string | undefined
const files = new Map<string, KeptFile>()

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `code-${count += 1}`
  files.clear()
  between = () => undefined
  pack = () => undefined
  bread = {
    design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'],
    drafts: [aDraft(2, shot(2), { from: 1, at: START + 60 }), aDraft(1, shot(1), { at: START })], rounds: [],
  }
  const studio = designStudio({
    designs: [bread], files, installation: board, piece: 40,
    between: (path, body) => between(path, body), pack: () => pack(),
  })
  const reply = (body: unknown) => new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    return isLaneAddonsRelayUrl(url) ? reply(studio.addons()) : await studio.fetch(url, init) ?? reply({})
  }) as typeof fetch
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  vi.useRealTimers()
  localStorage.clear()
  vi.restoreAllMocks()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  globalThis.fetch = originalFetch
})

const swift = 'import SwiftUI\npublic struct SlowBreadScreen: View {}'
const page: Start = { kit: 'web', needs: [], opens: 'sheet.html', writes: [] }
const begins: readonly Start[] = [
  page,
  {
    kit: 'swiftui', needs: [{ name: 'Xcode', from: '26' }, { name: 'iOS', from: '18' }], opens: 'swift/SlowBreadScreen.swift',
    writes: [{ at: 'page', language: 'swift', code: 'import SlowBreadDesign\n\nSlowBreadScreen()' }],
  },
  { kit: 'compose', needs: [], opens: 'DESIGN.md', writes: [{ at: { file: 'settings.gradle.kts' }, language: 'kotlin', code: 'include(":slow-bread")' }] },
]

type Contents = Readonly<Record<string, string | Uint8Array>>

/** Files as the engine packs them: they lie one after the other among other bytes. */
async function packed(contents: Contents, begin?: readonly Start[]) {
  const parts = Object.entries(contents).map(([path, content]) =>
    ({ path, text: typeof content === 'string', data: typeof content === 'string' ? new TextEncoder().encode(content) : content }))
  const bytes = Uint8Array.of(9, ...parts.flatMap(({ data }) => [...data, 0]))
  const starts = parts.map((_, index) => 1 + parts.slice(0, index).reduce((sum, { data }) => sum + data.length + 1, 0))
  const entries = await Promise.all(parts.map(async ({ path, text, data }, index) =>
    ({ path, from: starts[index]!, bytes: data.length, sha: await sha256(data), text })))
  const tar = await sha256(bytes)
  files.set(tar, { type: 'application/x-tar', bytes, entries, begin })
  return { tar, bytes }
}
async function released(version: string, draft: number, contents: Contents, begin?: readonly Start[]) {
  const { tar, bytes } = await packed(contents, begin)
  const release: Release = { version, draft, kind: 'first', at: START + 90 + draft, who: 'bakery', chosen: null, tar, bytes: bytes.length }
  return { release, bytes, tar }
}

function openAt(link: string) {
  resetRouterForTests(link)
  render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
}
/** Asks for the code of one release, from its place in the story. */
async function openVersion(version: string) {
  const heading = await screen.findByRole('heading', { name: version })
  fireEvent.click(within(heading.closest('li')!).getByRole('button', { name: '코드 받기' }))
}
/** The window over this draft or this version. */
const opened = async (called: string) => within(await screen.findByRole('dialog', { name: `slow-bread ${called}` }))
type Dialog = Awaited<ReturnType<typeof opened>>
const save = { name: /^이 파일 받기/ }
const close = (dialog: Dialog) => fireEvent.click(dialog.getByRole('button', { name: '닫기' }))
const choose = (dialog: Dialog, path: string) => fireEvent.change(dialog.getByRole('combobox', { name: '파일 선택' }), { target: { value: path } })
/** The file that is open, as somebody reads it. */
const shown = () => Array.from(document.querySelectorAll('.db-code-read .rich-code-line'), line => line.textContent).join('\n')

it('hands over a draft at one press, tells what an app needs and where its lines go, and comes back to that app', async () => {
  const { tar } = await packed({ 'sheet.html': '<h1>느린빵</h1>', 'DESIGN.md': '# slow-bread', 'swift/SlowBreadScreen.swift': swift }, begins)
  pack = () => tar
  const copied = vi.spyOn(navigator.clipboard, 'writeText').mockResolvedValue(undefined)
  openAt(designDraftLink(board, 'slow-bread', 2))
  fireEvent.click(await screen.findByRole('button', { name: '코드 받기' }))
  const dialog = await opened('시안 2')

  fireEvent.click(dialog.getByRole('radio', { name: 'iOS' }))
  expect(dialog.getByText(/Xcode 26.*iOS 18/)).toBeTruthy()
  await dialog.findByRole('link', save)
  expect(shown()).toBe(swift)
  fireEvent.click(within(dialog.getAllByRole('listitem')[1]!).getByRole('button'))
  await waitFor(() => expect(copied).toHaveBeenCalledWith('import SlowBreadDesign\n\nSlowBreadScreen()'))
  fireEvent.click(dialog.getByRole('radio', { name: 'Android' }))
  // Whoever hears the button hears what it copies.
  expect(dialog.getByRole('button', { name: /settings\.gradle\.kts/ })).toBeTruthy()

  close(dialog)
  fireEvent.click(await screen.findByRole('button', { name: '코드 받기' }))
  expect((await opened('시안 2')).getByRole('radio', { name: 'Android' }).getAttribute('aria-checked')).toBe('true')
})

it('makes the code of a draft anew for a release that does not say how to begin, and keeps that release in reach', async () => {
  const old = await released('1.0.0', 2, { 'DESIGN.md': '# 그때 나간 그대로' })
  const next = await packed({ 'DESIGN.md': '# slow-bread', 'sheet.html': '<h1>느린빵</h1>' }, [page])
  bread.releases = [old.release]
  pack = () => next.tar
  const cannot = { status: 'failed_before_effect', result: { code: 'unavailable', message: '글꼴을 받지 못했습니다.' } }
  between = (_, body) => (JSON.stringify(body).includes('"kind":"code"') ? Promise.resolve(Response.json(cannot)) : undefined)
  openAt(designStoryLink(board, 'slow-bread'))
  await openVersion('1.0.0')
  const dialog = await opened('1.0.0')

  expect(dialog.getByRole('alert').textContent).toContain('글꼴을 받지 못했습니다.')
  await dialog.findByRole('link', save)
  expect(shown()).toBe('# 그때 나간 그대로')
  expect(dialog.getByRole('button', { name: /^내려받기/ })).toBeTruthy()

  between = () => undefined
  fireEvent.click(dialog.getByRole('button', { name: '다시 묶기' }))
  const anew = await opened('시안 2')
  await anew.findByRole('link', save)
  expect(shown()).toBe('<h1>느린빵</h1>')

  fireEvent.click(anew.getByRole('button', { name: '1.0.0 그대로 보기' }))
  const asItWent = await opened('1.0.0')
  await asItWent.findByRole('link', save)
  expect(shown()).toBe('# 그때 나간 그대로')
  fireEvent.click(asItWent.getByRole('button', { name: /^시안 2/ }))
  expect((await opened('시안 2')).getByRole('radio', { name: '웹' })).toBeTruthy()
})

it('asks again while the studio packs, holds up nothing else meanwhile, and asks no more once nobody waits', async () => {
  const { tar, bytes } = await packed({ 'sheet.html': '<h1>느린빵</h1>' }, [page])
  const { entries, begin } = files.get(tar)!
  vi.useFakeTimers()
  const TAKES_MS = 1_000
  let packing = 2, asked = 0
  const line = openLine(async ({ kind }) => {
    const confirmed = (result: unknown) => ok({ status: 'confirmed', result })
    if (kind !== 'code') return confirmed({ revision: 0 })
    asked += 1
    await new Promise(resolve => setTimeout(resolve, TAKES_MS))
    packing -= 1
    return confirmed({ code: packing < 0 ? { tar, bytes: bytes.length, files: entries, begin } : null })
  })
  const code = codeOf(line, 'slow-bread', 2, () => true)
  expect(await line.read('element_sources', { design: 'slow-bread', draft: 2, mark: 'header' })).toMatchObject({ ok: true })
  expect(packing).toBe(2)
  await vi.advanceTimersByTimeAsync(3 * TAKES_MS + 2 * LOOKS_AGAIN_MS)
  expect(await code).toMatchObject({ ok: true, value: { tar, begin } })
  expect(asked).toBe(3)

  packing = 9
  let waits = true
  const left = codeOf(line, 'slow-bread', 2, () => waits)
  await vi.advanceTimersByTimeAsync(TAKES_MS)
  waits = false
  await vi.advanceTimersByTimeAsync(LOOKS_AGAIN_MS)
  expect(await left).toBeNull()
  expect(asked).toBe(4)
})

it('saves the whole release under its name when all of its bytes are here', async () => {
  const { release, bytes } = await released('1.0.0', 2, { 'sheet.html': '<h1>느린빵</h1>' }, [page])
  bread.releases = [release]
  const kept: Blob[] = []
  const saved: string[] = []
  vi.spyOn(URL, 'createObjectURL').mockImplementation((file) => { kept.push(file as Blob); return 'blob:release' })
  vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) { saved.push(this.download) })
  openAt(designStoryLink(board, 'slow-bread'))
  await openVersion('1.0.0')
  const dialog = await opened('1.0.0')
  await dialog.findByRole('link', save)
  fireEvent.click(dialog.getByRole('button', { name: /^내려받기/ }))

  await waitFor(() => expect(saved).toEqual(['slow-bread-1.0.0.tar']))
  const tar = kept.find(({ type }) => type === 'application/x-tar')!
  expect([...new Uint8Array(await tar.arrayBuffer())]).toEqual([...bytes])
  close(dialog)
  await openVersion('1.0.0')
  await (await opened('1.0.0')).findByRole('link', { name: /^내려받기/ })
  expect(saved).toHaveLength(1)
})

const markup = '<img src="https://example.org/tracker" alt="불러오지 않음"><h1>새벽 vs 노을</h1>'
const binary = Uint8Array.of(0, 255, 2)
const publish = (version: string, draft: number, title: string) =>
  released(version, draft, { 'components/Title.html': title, 'icon.png': binary }, [{ ...page, opens: 'components/Title.html' }])

it('shows markup as text, saves binary bytes on their own and retires both links', async () => {
  const blobs: Blob[] = []
  vi.spyOn(URL, 'createObjectURL').mockImplementation(file => 'blob:file' + blobs.push(file as Blob))
  const revoke = vi.spyOn(URL, 'revokeObjectURL')
  bread.releases = [(await publish('1.0.0', 1, markup)).release]
  openAt(designStoryLink(board, 'slow-bread'))
  await openVersion('1.0.0')
  const dialog = await opened('1.0.0')
  expect((await dialog.findByRole('link', save)).getAttribute('download')).toBe('Title.html')
  expect(shown()).toBe(markup)
  expect(dialog.queryByRole('img')).toBeNull()
  choose(dialog, 'icon.png')
  expect((await dialog.findByRole('link', save)).getAttribute('download')).toBe('icon.png')
  expect(shown()).toBe('')
  expect(revoke).toHaveBeenCalledWith('blob:file1')
  expect([...new Uint8Array(await blobs[1]!.arrayBuffer())]).toEqual([...binary])
  close(dialog)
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
  const old = await publish('1.0.0', 1, markup)
  bread.releases = [(await publish('1.0.1', 2, latest)).release, old.release]
  const paused = pauseFirstPiece(old.tar)
  const make = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:file')
  openAt(designStoryLink(board, 'slow-bread'))
  await openVersion('1.0.0')
  const resume = await paused()
  close(await opened('1.0.0'))
  await openVersion('1.0.1')
  resume()
  await (await opened('1.0.1')).findByRole('link', save)
  expect(shown()).toBe(latest)
  expect(make).toHaveBeenCalledTimes(1)
  expect(await (make.mock.calls[0]![0] as Blob).text()).toBe(latest)
})

it('discards a superseded read and refuses changed contents before showing a link', async () => {
  const { release, bytes, tar } = await publish('1.0.0', 1, markup)
  bread.releases = [release]
  const paused = pauseFirstPiece(tar)
  const make = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:file')
  openAt(designStoryLink(board, 'slow-bread'))
  await openVersion('1.0.0')
  const resume = await paused()
  const dialog = await opened('1.0.0')
  bytes[bytes.length - 2] = 9
  choose(dialog, 'icon.png')
  resume()
  await dialog.findByRole('alert')
  expect(dialog.queryByRole('link')).toBeNull()
  expect(make).not.toHaveBeenCalled()
  bytes[bytes.length - 2] = 2
  fireEvent.click(dialog.getByRole('button', { name: '다시 읽기' }))
  expect((await dialog.findByRole('link', save)).getAttribute('download')).toBe('icon.png')
})
