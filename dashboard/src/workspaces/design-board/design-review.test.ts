import { storedUpload } from '../../test-support/attachment-upload'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import * as images from '../../components/attachments/validation'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designDraftLink } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, designStudio } from '../../test-support/design-worker'
import { chatFrame, chatResponse, runStarted } from '../../test-support/keeper-run-frames'
import { isKeepersRosterGqlUrl, makeKeepersRosterGqlEnvelope } from '../../test-support/keepers-graphql'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { DesignBoard } from './design-board'

const design = 'game-time'
const owner = 'court'
const id = 'att_' + 'b'.repeat(64)
const original = 'https://example.org/card?round=2#game'
const image = new File(['screen'], 'scoreboard.png', { type: 'image/png' })
const attachment = { attachment_id: id, url: '/api/v1/attachments/' + id, mime_type: image.type, filename: image.name, bytes: image.size }
const shot = { frame: '390', width: 390, height: 844, picture: 'c'.repeat(64), glance: 'd'.repeat(64) }
const pin = { draft: 2, frame: '390', x: 25, y: 130, say: '중계가 어디야?', id: 2, at: 1_798_000_000 }
const press = async (name: string) => fireEvent.click(await screen.findByRole('button', { name }))
const sending = () => screen.getByRole<HTMLButtonElement>('button', { name: '수정 요청 보내기' })
const enter = (name: string, value: string) => fireEvent.input(screen.getByLabelText(name), { target: { value } })

let counter = 0
let studio: ReturnType<typeof designStudio>
let messages: Record<string, unknown>[]
let uploads: unknown[]
let respond: (body: Record<string, unknown>) => Response
let upload: (init?: RequestInit) => Response | Promise<Response>
let allowed: boolean
let install: string

beforeEach(() => {
  messages = []
  uploads = []
  allowed = true
  install = 'design-review-' + ++counter
  authSession.value = makeSignedInSession()
  studio = designStudio({ installation: install, designs: [{
    design, owner, brief: '경기 표지', frames: ['390'], rounds: [],
    drafts: [aDraft(2, [shot]), aDraft(1, [shot])],
    pins: [
      pin, { ...pin, id: 3, say: '선택 해제' }, { ...pin, id: 4, draft: 1, say: '다른 시안' },
      { ...pin, id: 5, on: '경기\n점수판', say: '점수가 먼저 보입니다\n시간은 작습니다', who: 'scout' },
      { ...pin, id: 6, say: '색이 많습니다', who: 'scout' },
    ],
  }] })
  upload = init => storedUpload(init, { ...attachment, kind: 'image' })
  respond = body => chatResponse([chatFrame(runStarted({ operationId: String(body.request_id), state: 'Queued', queuedCount: 1 }))])
  vi.spyOn(images, 'readImageDimensions').mockResolvedValue({ width: 780, height: 1688 })
  vi.spyOn(images, 'createLocalPreviewUrl').mockReturnValue('blob:board-review')
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) return Response.json(studio.addons())
    if (isKeepersRosterGqlUrl(url, init)) return Response.json(makeKeepersRosterGqlEnvelope({
      keepers: [{ name: owner, ownership: allowed ? { kind: 'operator' } : { kind: 'person', owner_account_id: 'someone-else' } }],
    }))
    const path = new URL(url, 'https://dashboard.invalid').pathname
    if (path === '/api/v1/attachments/limits') return Response.json({ data: { max_bytes: 2048, max_video_bytes: 2048 } })
    if (path === '/api/v1/attachments') { uploads.push(init?.body); return upload(init) }
    if (path === '/api/v1/keepers/chat/stream') {
      const body = JSON.parse(String(init?.body)) as Record<string, unknown>
      messages.push(body)
      return respond(body)
    }
    return await studio.fetch(url, init) ?? Response.json({})
  }))
})

afterEach(() => {
  cleanup()
  localStorage.clear()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

function openDraft(n = 2) {
  resetRouterForTests(designDraftLink(install, design, n))
  render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${install} />`)
}

async function bringReference() {
  await press('화면 가져오기')
  enter('원본 링크', original)
  fireEvent.change(screen.getByLabelText('이미지 선택'), { target: { files: [image] } })
  await press('가져오기')
  return screen.findByRole('figure', { name: '참고 화면' })
}

async function chooseOwner() {
  const recipient = screen.getByRole<HTMLSelectElement>('combobox', { name: '받는 Keeper' })
  expect(recipient.value).toBe('')
  expect(sending().disabled).toBe(true)
  await waitFor(() => expect(screen.getByRole<HTMLOptionElement>('option', { name: /court/ }).disabled).toBe(false))
  fireEvent.change(recipient, { target: { value: owner } })
  await waitFor(() => expect(sending().disabled).toBe(false))
}

async function ask() {
  await press('수정 요청')
  await chooseOwner()
}

const implementation = () => screen.queryByRole('link', { name: /구현 화면/ })

function actionOf(init: RequestInit | undefined) {
  if (typeof init?.body !== 'string') return undefined
  const body = JSON.parse(init.body) as { arguments?: { action?: { kind?: string } } }
  return body.arguments?.action?.kind
}

it('shares a link on just the named draft without fetching, pinning or sending it', async () => {
  openDraft()
  await press('구현 링크 추가')
  for (const invalid of ['//example.org', 'https://someone@example.org/', 'javascript:void(0)', 'https://']) {
    enter('구현 화면 주소', invalid)
    expect(screen.getByRole<HTMLButtonElement>('button', { name: '링크 저장' }).disabled).toBe(true)
  }
  enter('구현 화면 주소', original)
  await press('링크 저장')
  await waitFor(() => expect(implementation()?.getAttribute('href')).toBe(original))
  expect(implementation()?.getAttribute('rel')).toContain('noreferrer')
  cleanup()
  openDraft(1)
  await screen.findByRole('button', { name: '구현 링크 추가' })
  expect(implementation()).toBeNull()
  cleanup()
  openDraft()
  await press('링크 편집')
  const changed = 'https://example.org/weekly'
  enter('구현 화면 주소', changed)
  await press('링크 저장')
  await waitFor(() => expect(implementation()?.getAttribute('href')).toBe(changed))
  await press('링크 편집')
  await press('연결 해제')
  await waitFor(() => expect(implementation()).toBeNull())
  expect(studio.calls.filter(one => !['design', 'pictures', 'board'].includes(String(one.kind)))).toEqual([
    { kind: 'implementation', design, draft: 2, url: original },
    { kind: 'implementation', design, draft: 2, url: changed, previous: original },
    { kind: 'unlink_implementation', design, draft: 2, previous: changed },
  ])
  expect(vi.mocked(fetch).mock.calls.some(([url]) => String(url).startsWith('https://example.org/'))).toBe(false)
  expect([messages, uploads, studio.answers]).toEqual([[], [], []])
})

it('keeps an unsubmitted address while looking at a pin on the same draft', async () => {
  openDraft()
  await press('구현 링크 추가')
  enter('구현 화면 주소', original)
  const comparison = screen.getByRole<HTMLSelectElement>('combobox', { name: '비교할 버전' })
  expect(comparison.disabled).toBe(true)
  await press('남긴 말: ' + pin.say)
  expect(screen.queryByRole('form', { name: '구현 링크 편집' })).toBeNull()
  fireEvent.keyDown(window, { key: 'Escape' })
  expect(screen.getByRole<HTMLInputElement>('textbox', { name: '구현 화면 주소' }).value).toBe(original)
  expect(studio.calls.some(action => action.kind === 'implementation')).toBe(false)
  await press('닫기')
  expect(comparison.disabled).toBe(false)
  expect(implementation()).toBeNull()
})

it('keeps a reopened implementation draft when the first save is acknowledged', async () => {
  let acknowledge!: () => void
  const receipt = new Promise<void>(resolve => { acknowledge = resolve })
  const send = studio.fetch.bind(studio)
  vi.spyOn(studio, 'fetch').mockImplementation(async (url, init) => {
    const response = await send(url, init)
    if (actionOf(init) === 'implementation') await receipt
    return response
  })

  openDraft()
  await press('구현 링크 추가')
  enter('구현 화면 주소', original)
  await press('링크 저장')
  const writes = () => studio.calls.filter(action => action.kind === 'implementation')
  await waitFor(() => expect(writes()).toHaveLength(1))
  await press('구현 링크 추가')
  expect(screen.queryByLabelText('구현 화면 주소')).toBeNull()
  await press('구현 링크 추가')
  const next = 'https://example.org/next'
  enter('구현 화면 주소', next)

  await act(async () => { acknowledge() })
  await waitFor(() => expect(implementation()?.getAttribute('href')).toBe(original))
  expect(screen.getByLabelText<HTMLInputElement>('구현 화면 주소').value).toBe(next)
  expect(screen.getByRole<HTMLButtonElement>('button', { name: '링크 저장' }).disabled).toBe(true)
  expect(writes()).toHaveLength(1)
})

it('confirms a saved link after a failed read without writing it twice', async () => {
  openDraft()
  await press('구현 링크 추가')
  enter('구현 화면 주소', original)
  let miss = true
  const send = studio.fetch.bind(studio)
  vi.spyOn(studio, 'fetch').mockImplementation(async (url, init) => {
    if (miss && actionOf(init) === 'design') {
      miss = false
      return Response.json({ status: 'failed_before_effect', result: { message: 'offline' } })
    }
    return send(url, init)
  })
  await press('링크 저장')
  await screen.findByText(/현재 링크를 확인하지 못했습니다/)
  expect(implementation()).toBeNull()
  await press('다시 읽기')
  await waitFor(() => expect(implementation()?.getAttribute('href')).toBe(original))
  await waitFor(() => expect(screen.queryByLabelText('구현 화면 주소')).toBeNull())
  expect(studio.calls.filter(action => action.kind === 'implementation')).toHaveLength(1)
})

it('does not overwrite a link another operator just saved', async () => {
  openDraft()
  await press('구현 링크 추가')
  enter('구현 화면 주소', 'https://example.org/mine')
  await studio.fetch('/api/v1/lane-addons/operator', { body: JSON.stringify({
    installation_id: install, addon_id: 'design-studio',
    arguments: { action: { kind: 'implementation', design, draft: 2, url: original } },
  }) })
  await press('링크 저장')
  await screen.findByText(/최신 주소를 확인/)
  expect(implementation()?.getAttribute('href')).toBe(original)
  expect(screen.getByRole<HTMLButtonElement>('button', { name: '링크 저장' }).disabled).toBe(true)
})

it('compares a local image without an upload or a draft, and keeps the original link on this board', async () => {
  openDraft()
  const reference = await bringReference()
  expect(reference.hasAttribute('data-draft')).toBe(false)
  expect(reference.querySelector('img')?.getAttribute('src')).toBe('blob:board-review')
  expect(screen.getByRole('link', { name: /원본 열기/ }).getAttribute('href')).toBe(original)
  expect(fetch).not.toHaveBeenCalledWith(original, expect.anything())
  fireEvent.click(reference.querySelector('img')!)
  expect(screen.queryByLabelText('직접 쓰기')).toBeNull()
  expect(uploads).toHaveLength(0)
  cleanup()
  openDraft(1)
  await screen.findByRole('link', { name: /원본 열기/ })
  await press('참고 화면 변경')
  await press('참고 화면 빼기')
  expect(screen.queryByRole('link', { name: /원본 열기/ })).toBeNull()
  expect(studio.calls.every(action => action.kind === 'design' || action.kind === 'pictures')).toBe(true)
})

it('keeps a previous link when a replacement is unsafe or undecodable', async () => {
  openDraft()
  await press('화면 가져오기')
  enter('원본 링크', original)
  await press('가져오기')
  await press('참고 화면 변경')
  for (const link of ['javascript:alert(1)', 'https://user@example.org', '//other.example.org']) {
    enter('원본 링크', link)
    await press('가져오기')
    expect(screen.getByRole('link', { name: /원본 열기/ }).getAttribute('href')).toBe(original)
  }
  enter('원본 링크', 'https://other.example.org')
  vi.mocked(images.readImageDimensions).mockResolvedValueOnce(null)
  fireEvent.change(screen.getByLabelText('이미지 선택'), { target: { files: [image] } })
  await press('가져오기')
  await screen.findByText(/이미지를 읽지 못했습니다/)
  expect(screen.getByRole('link', { name: /원본 열기/ }).getAttribute('href')).toBe(original)
  expect(uploads).toHaveLength(0)
})

it('takes a pasted screenshot on opening and rejects a dropped page without replacing it', async () => {
  openDraft()
  await press('화면 가져오기')
  const area = screen.getByRole('group', { name: '참고 화면 가져오기' })
  expect(document.activeElement).toBe(area)
  fireEvent.paste(area, { clipboardData: { files: [image] } })
  await press('가져오기')
  const picture = await screen.findByRole('img', { name: image.name })
  await press('참고 화면 변경')
  const page = new File(['<title>page</title>'], 'index.html', { type: 'text/html' })
  fireEvent.drop(screen.getByRole('group', { name: '참고 화면 가져오기' }), { dataTransfer: { files: [page] } })
  await screen.findByText(/PNG, JPEG/)
  expect(picture.isConnected).toBe(true)
  expect(uploads).toHaveLength(0)
})

it('honours a new paste during decoding even when the first image finishes while the next one is loading', async () => {
  let first!: (size: { width: number; height: number }) => void
  let second!: (size: { width: number; height: number }) => void
  vi.mocked(images.readImageDimensions)
    .mockImplementationOnce(() => new Promise(resolve => { first = resolve }))
    .mockImplementationOnce(() => new Promise(resolve => { second = resolve }))
  openDraft()
  await press('화면 가져오기')
  const area = screen.getByRole('group', { name: '참고 화면 가져오기' })
  fireEvent.drop(area, { dataTransfer: { files: [image] } })
  await press('가져오기')
  expect(document.activeElement).toBe(area)
  const newer = new File(['second'], 'latest.png', { type: 'image/png' })
  fireEvent.paste(area, { clipboardData: { files: [newer] } })
  await press('가져오기')
  await act(async () => first({ width: 600, height: 900 }))
  expect(screen.queryByRole('figure', { name: '참고 화면' })).toBeNull()
  await act(async () => second({ width: 360, height: 640 }))
  expect(screen.getByRole('img', { name: newer.name })).toBeTruthy()
  expect(uploads).toHaveLength(0)
})

it('queues the chosen pins for the design owner with no implicit transfer or answer', async () => {
  openDraft()
  await bringReference()
  await ask()
  fireEvent.click(screen.getByRole('checkbox', { name: /선택 해제/ }))
  // What a Keeper said goes only when the person picks it.
  fireEvent.click(screen.getByRole('checkbox', { name: /점수가 먼저 보입니다/ }))
  enter('수정할 내용', '경기장 옆에 붙여줘')
  expect(messages).toHaveLength(0)
  fireEvent.click(sending())
  await screen.findByText(/서버가 접수했습니다/)
  expect(messages).toHaveLength(1)
  expect(messages[0]).toMatchObject({ name: owner, message: expect.stringContaining('game-time/2') })
  const text = messages[0]?.message
  for (const include of [pin.say, pin.frame, '(25, 130)', '경기장 옆에 붙여줘']) expect(text).toContain(include)
  for (const omit of ['선택 해제', '다른 시안', '색이 많습니다', original]) expect(text).not.toContain(omit)
  // Its reader can tell the words of another Keeper from those of the person.
  const lineOf = (say: string) => String(text).split('\n').find(line => line.includes(say))
  expect(lineOf('시간은 작습니다')).toMatch(/scout의 메모.*경기 점수판.*점수가 먼저 보입니다/)
  expect(lineOf(pin.say)).not.toContain('scout')
  expect(messages[0]).not.toHaveProperty('attachments')
  expect(messages[0]).not.toHaveProperty('admission_intent')
  expect(uploads).toHaveLength(0)
  expect(studio.answers).toHaveLength(0)
})

it('retains the same message and attachment after an uncertain acceptance across a comparison change', async () => {
  const accept = respond
  respond = body => messages.length === 1 ? chatResponse([]) : accept(body)
  openDraft()
  await bringReference()
  await press('수정 요청')
  fireEvent.click(screen.getByRole('checkbox', { name: /자료 함께 보내기/ }))
  await waitFor(() => expect(screen.getByRole<HTMLOptionElement>('option', { name: /court/ }).disabled).toBe(false))
  expect(screen.queryByRole('link', { name: '대화 보기' })).toBeNull()
  fireEvent.click(sending())
  expect(uploads).toEqual([])
  expect(messages).toEqual([])
  await chooseOwner()
  fireEvent.click(sending())
  await screen.findByText(/접수 여부를 확인하지 못했습니다/)
  fireEvent.change(screen.getByRole('combobox'), { target: { value: '1' } })
  await press('수정 요청')
  await press('같은 요청 다시 보내기')
  await screen.findByText(/서버가 접수했습니다/)
  expect(uploads).toEqual([image])
  expect(messages).toHaveLength(2)
  expect(messages[1]).toEqual(messages[0])
  expect(messages[0]).toMatchObject({
    request_id: expect.any(String), message: expect.stringContaining(original),
    user_blocks: [expect.objectContaining({ type: 'text' }), { type: 'attachment', attachment_id: id }],
  })
})

it('keeps the request editable without sending a partial message when the upload fails', async () => {
  upload = () => Response.json({ error: 'invalid image' }, { status: 400 })
  openDraft()
  await bringReference()
  await ask()
  enter('수정할 내용', '먼저 확인해줘')
  fireEvent.click(screen.getByRole('checkbox', { name: /자료 함께 보내기/ }))
  fireEvent.click(sending())
  await screen.findByText(/첨부하지 못해/)
  expect(messages).toHaveLength(0)
  expect(screen.getByLabelText<HTMLTextAreaElement>('수정할 내용').value).toBe('먼저 확인해줘')
})

it('lets a different request go out after a lost response without replaying the earlier request', async () => {
  const accept = respond
  respond = body => messages.length === 1 ? chatResponse([]) : accept(body)
  openDraft()
  await ask()
  enter('수정할 내용', '줄 맞춰줘')
  fireEvent.click(sending())
  await press('새 요청 쓰기')
  expect(messages).toHaveLength(1)
  enter('수정할 내용', '다른 색으로 보여줘')
  await chooseOwner()
  fireEvent.click(sending())
  await screen.findByText(/서버가 접수했습니다/)
  expect(messages).toHaveLength(2)
  expect(messages[1]?.request_id).not.toBe(messages[0]?.request_id)
  expect(messages[1]?.message).not.toContain('줄 맞춰줘')
})

it('does not pass a pending attachment, reference or message to another session', async () => {
  let finish!: () => void
  upload = init => new Promise<Response>(resolve => {
    finish = () => resolve(storedUpload(init, { ...attachment, kind: 'image' }))
  })
  openDraft()
  await bringReference()
  await ask()
  fireEvent.click(screen.getByRole('checkbox', { name: /자료 함께 보내기/ }))
  fireEvent.click(sending())
  await waitFor(() => expect(uploads).toHaveLength(1))
  await act(async () => {
    authSession.value = makeSignedInSession({ accountId: 'other-account' })
    bumpSessionEpoch()
    finish()
  })
  await screen.findByRole('button', { name: '화면 가져오기' })
  expect(screen.queryByRole('link', { name: /원본 열기/ })).toBeNull()
  expect(messages).toHaveLength(0)
})

it('keeps comparison usable without permission to chat with the designer', async () => {
  allowed = false
  openDraft()
  await bringReference()
  await press('수정 요청')
  await screen.findByText(/대화할 수 있는지 확인하지 못했습니다/)
  expect(sending().disabled).toBe(true)
  expect(screen.getByRole<HTMLOptionElement>('option', { name: /court/ }).disabled).toBe(true)
  expect(screen.queryByRole('link', { name: '대화 보기' })).toBeNull()
  expect(screen.getByRole('figure', { name: '참고 화면' })).toBeTruthy()
  expect(messages).toHaveLength(0)
})
