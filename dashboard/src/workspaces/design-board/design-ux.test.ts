// Unit and interaction tests for Design Board UX quick wins.

import { storedUpload } from '../../test-support/attachment-upload'
import { signal } from '@preact/signals-react'
import { act, cleanup, createEvent, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import * as images from '../../components/attachments/validation'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { designBoardPath, designDraftLink, designStoryLink } from '../../routes/paths'
import { navigate, resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, type KeptDesign } from '../../test-support/design-worker'
import { graphqlOperation } from '../../test-support/graphql-request'
import { chatFrame, chatResponse, runStarted } from '../../test-support/keeper-run-frames'
import { isKeepersRosterGqlUrl, makeKeepersRosterGqlEnvelope } from '../../test-support/keepers-graphql'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { loadKeeperRosterSource } from '../keepers/keeper-roster-read'
import type { Card, Pin, Release, Shot } from './design-answers'
import { DesignBoard, type Board } from './design-board'
import { DesignCases } from './design-cases'
import { TakeCode } from './design-code'
import { ImplementationEditor } from './design-implementation'
import { revisionScrollTop, scaleFor, zoomIn, zoomOut } from './design-lie'
import { openLine, type Line } from './design-line'
import { frameLabel, frameName, zoomLabel } from './design-look'
import { admit, admitToProject, DesignReaders } from './design-readers'
import { messageOf as revisionMessageOf, pinContext, pinLabel, revisionRecipients } from './design-revision'
import { SourceButton } from './design-sources'
import { stageHotkeyOf } from './design-stand'
import { messageOf as startMessageOf } from './design-start'
import { openStore, type Design, type Known } from './design-store'
import { filterWaiting } from './design-waiting'

const START = 1_798_000_000

const makeShot = (frame: string, width: number, height: number, fill: string): Shot => ({
  frame, width, height, picture: fill.repeat(64), glance: fill.repeat(64),
})

function keyEvent(init: KeyboardEventInit, target: EventTarget = document.body): KeyboardEvent {
  const event = new KeyboardEvent('keydown', init)
  Object.defineProperty(event, 'target', { value: target, configurable: true })
  return event
}

afterEach(() => {
  cleanup()
  localStorage.clear()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('design-board pure UX logic', () => {
  it('moves only as far as a short draft needs after the revision panel opens', () => {
    // The compact heading takes 60px. At 390px the example card is 299px tall.
    expect(revisionScrollTop(67, 60, 299, 356)).toBe(60)
    expect(revisionScrollTop(0, 60, 299, 356)).toBe(3)
    expect(revisionScrollTop(24, 60, 299, 356)).toBe(24)
    expect(revisionScrollTop(0, 60, 299.25, 356)).toBe(4)
    expect(revisionScrollTop(120, 60, 844, 356)).toBe(120)
    expect(revisionScrollTop(120, 60, 299, 0)).toBe(120)
  })

  it('computes explicit zoom scales and stepping without breaking fit scaling', () => {
    expect(scaleFor(390, 390)).toBe(1)
    expect(scaleFor(300, 390, 'fit')).toBeCloseTo(300 / 390)
    expect(scaleFor(300, 390, 0.5)).toBe(0.5)
    expect(scaleFor(300, 390, 1)).toBe(1)
    expect(scaleFor(300, 390, 2)).toBe(2)

    const at = (fit: number, whole = fit) => ({ fit, whole })
    expect(zoomIn('fit', at(0.4))).toBe(0.5)
    expect(zoomIn('fit', at(0.7))).toBe(1)
    expect(zoomIn('fit', at(1))).toBe(2)
    expect(zoomIn('whole', at(0.7, 0.2))).toBe(0.5)
    expect(zoomIn(0.5, at(1))).toBe(1)
    expect(zoomIn(1, at(1))).toBe(2)
    // The keys go on where the buttons end, as near as a pinch.
    expect(zoomIn(2, at(1))).toBe(4)
    expect(zoomIn(4.2, at(1))).toBe(8)
    expect(zoomIn(8, at(1))).toBe(8)

    expect(zoomOut('fit', at(1))).toBe(0.5)
    expect(zoomOut('fit', at(0.4))).toBe('fit')
    expect(zoomOut(8, at(1))).toBe(4)
    expect(zoomOut(2, at(1))).toBe(1)
    expect(zoomOut(1, at(1))).toBe(0.5)
    expect(zoomOut(0.5, at(1))).toBe(0.5)
    // The last step has all of them in view, wherever that is.
    expect(zoomOut('fit', at(0.7, 0.6))).toBe('whole')
    expect(zoomOut(0.5, at(0.7, 0.2))).toBe('whole')
    expect(zoomOut('whole', at(0.7, 0.2))).toBe('whole')

    expect(zoomLabel('fit')).toBe('맞춤')
    expect(zoomLabel(0.5)).toBe('50%')
    expect(zoomLabel(1)).toBe('100%')
    expect(zoomLabel(2)).toBe('200%')
  })

  it('formats distinct visible labels and accessible names for viewport frames', () => {
    expect(frameLabel('390')).toBe('390')
    expect(frameLabel('768')).toBe('768')
    expect(frameLabel('1440')).toBe('1440')
    expect(frameLabel('1440 dark')).toBe('1440 다크')
    expect(frameLabel('1920x1080')).toBe('1920×1080')
    expect(frameLabel('1920x1080 dark')).toBe('1920×1080 다크')

    expect(frameName({ name: '390', width: 390 })).toBe('휴대폰 390')
    expect(frameName({ name: '768', width: 768 })).toBe('태블릿 768')
    expect(frameName({ name: '1440', width: 1440 })).toBe('넓은 화면 1440')
    expect(frameName({ name: '1440 dark', width: 1440 })).toBe('넓은 화면 1440 다크')
    expect(frameName({ name: '1920x1080', width: 1920 })).toBe('1920×1080')
  })

  it('includes pin mark and text target in revision labels and prompts, and dedupes recipients', () => {
    const both: Pin = { id: 1, draft: 2, frame: '390', x: 24, y: 80, mark: 'h1.title', on: '오늘 경기', say: '더 크게', at: START }
    const markOnly: Pin = { id: 2, draft: 2, frame: '390', x: 10, y: 20, mark: '.cta', on: '   ', say: '색 강조', at: START }
    const onOnly: Pin = { id: 3, draft: 2, frame: '1440', x: 12, y: 34, on: '중계 보기', say: '위로', at: START }
    const bare: Pin = { id: 4, draft: 2, frame: '390', x: 5, y: 6, say: '여백 늘리기', at: START }

    expect(pinContext(both)).toBe('h1.title 「오늘 경기」')
    expect(pinContext(markOnly)).toBe('.cta')
    expect(pinContext(onOnly)).toBe('「중계 보기」')
    expect(pinContext(bare)).toBe('')

    expect(pinLabel(both)).toBe('390 · h1.title 「오늘 경기」 · 더 크게')
    expect(pinLabel(bare)).toBe('390 · 여백 늘리기')

    const message = revisionMessageOf('game-time', 2, [both, bare], '간격 정리', null, null)
    expect(message).toContain('• 390 화면 (24, 80)에 남긴 메모 (h1.title 「오늘 경기」) — 더 크게')
    expect(message).toContain('• 390 화면 (5, 6)에 남긴 메모 — 여백 늘리기')
    expect(message).toContain('간격 정리')

    expect(revisionRecipients({ owner: 'bakery', readers: ['flour', 'bakery', 'oven', 'flour', ''] }))
      .toEqual(['bakery', 'flour', 'oven'])
  })

  it('guards stage hotkeys against editable inputs and classifies V, H, zoom, and help keys', () => {
    expect(stageHotkeyOf(keyEvent({ key: 'v', code: 'KeyV' }), 2)).toEqual({ kind: 'cycle-view' })
    expect(stageHotkeyOf(keyEvent({ key: 'V', code: 'KeyV', shiftKey: true }), 2)).toEqual({ kind: 'cycle-view' })
    expect(stageHotkeyOf(keyEvent({ key: 'ㅍ', code: 'KeyV' }), 2)).toEqual({ kind: 'cycle-view' })
    expect(stageHotkeyOf(keyEvent({ key: 'h', code: 'KeyH' }), 2)).toEqual({ kind: 'toggle-pins' })
    expect(stageHotkeyOf(keyEvent({ key: 'ㅗ', code: 'KeyH' }), 2)).toEqual({ kind: 'toggle-pins' })
    expect(stageHotkeyOf(keyEvent({ key: '0', code: 'Digit0' }), 2)).toEqual({ kind: 'zoom-fit' })
    expect(stageHotkeyOf(keyEvent({ key: '+', code: 'Equal', shiftKey: true }), 2)).toEqual({ kind: 'zoom-in' })
    expect(stageHotkeyOf(keyEvent({ key: '=', code: 'Equal' }), 2)).toEqual({ kind: 'zoom-in' })
    expect(stageHotkeyOf(keyEvent({ key: '-', code: 'Minus' }), 2)).toEqual({ kind: 'zoom-out' })
    expect(stageHotkeyOf(keyEvent({ key: '?', code: 'Slash', shiftKey: true }), 2)).toEqual({ kind: 'toggle-help' })
    expect(stageHotkeyOf(keyEvent({ key: 'Escape' }), 2, true)).toEqual({ kind: 'close-help' })
    expect(stageHotkeyOf(keyEvent({ key: 'Escape' }), 2, false)).toBeNull()

    const editableHost = document.createElement('div')
    editableHost.setAttribute('contenteditable', 'true')
    const editableChild = document.createElement('span')
    editableHost.appendChild(editableChild)

    for (const target of [
      document.createElement('input'),
      document.createElement('textarea'),
      document.createElement('select'),
      editableHost,
      editableChild,
    ]) {
      expect(stageHotkeyOf(keyEvent({ key: 'v', code: 'KeyV' }, target), 2)).toBeNull()
      expect(stageHotkeyOf(keyEvent({ key: 'h', code: 'KeyH' }, target), 2)).toBeNull()
      expect(stageHotkeyOf(keyEvent({ key: '?', shiftKey: true }, target), 2)).toBeNull()
      expect(stageHotkeyOf(keyEvent({ key: '0' }, target), 2)).toBeNull()
    }

    expect(stageHotkeyOf(keyEvent({ key: 'v', ctrlKey: true }), 2)).toBeNull()
    expect(stageHotkeyOf(keyEvent({ key: 'h', metaKey: true }), 2)).toBeNull()
    expect(stageHotkeyOf(keyEvent({ key: '0', altKey: true }), 2)).toBeNull()
    expect(stageHotkeyOf(keyEvent({ key: 'v', isComposing: true }), 2)).toBeNull()
  })

  it('filters waiting rounds and designs by query and status tab', () => {
    const shot = [makeShot('390', 390, 844, 'a')]
    const breadCard: Card = {
      design: 'slow-bread', brief: '동네 빵집 메뉴', owner: 'bakery', drafts: 2,
      last: aDraft(2, shot), release: null, at: START,
    }
    const courtCard: Card = {
      design: 'game-time', brief: '경기 일정표', owner: 'court', drafts: 1,
      last: aDraft(1, [], { state: 'drawing' }), release: null, at: START + 10,
    }
    const posterCard: Card = {
      design: 'spring-poster', brief: '봄 축제 안내', owner: 'artist', drafts: 1,
      last: aDraft(1, shot), release: '1.0.0', at: START + 20,
    }
    const round = aRound('slow-bread', 1, { 1: shot, 2: shot }, [1, 2])
    const designs = [breadCard, courtCard, posterCard]
    const cards = { 'slow-bread': breadCard, 'game-time': courtCard, 'spring-poster': posterCard }

    expect(filterWaiting([round], designs, cards, '', 'all').designs.map(c => c.design))
      .toEqual(['slow-bread', 'game-time', 'spring-poster'])
    expect(filterWaiting([round], designs, cards, '', 'waiting').designs.map(c => c.design))
      .toEqual(['slow-bread'])
    expect(filterWaiting([round], designs, cards, '', 'drawing')).toEqual({
      waiting: [], designs: [courtCard],
    })
    expect(filterWaiting([round], designs, cards, 'COURT', 'all').designs.map(c => c.design))
      .toEqual(['game-time'])
    expect(filterWaiting([round], designs, cards, '빵집', 'all')).toEqual({
      waiting: [round], designs: [breadCard],
    })
  })

  it('includes reference link and attachment notice in start request message', () => {
    const file = new File(['img'], 'ref.png', { type: 'image/png' })
    const message = startMessageOf('경기 카드 만들어 주세요', undefined, {
      image: { file, width: 390, height: 844 },
      link: new URL('https://example.org/ref'),
    })
    expect(message).toContain('참고할 원본 — https://example.org/ref')
    expect(message).toContain('첨부한 화면도 참고해 주세요.')
    expect(startMessageOf('단독 요청', undefined, null)).not.toContain('참고할 원본')
  })
})

describe('design-board UX interactions', () => {
  let serial = 0

  function setupBoard(designs: readonly KeptDesign[], options?: {
    /** Read again whenever the roster is. */
    readonly keepers?: readonly { readonly name: string; readonly paused?: boolean }[]
    readonly onChat?: (body: Record<string, unknown>) => void
    readonly chatReply?: () => Response
    readonly onUpload?: (body: unknown) => void
    readonly uploadGate?: Promise<void>
  }) {
    const installation = `ux-${serial += 1}`
    authSession.value = makeSignedInSession()
    const studio = designStudio({ installation, designs })
    const keepers = options?.keepers ?? [{ name: 'bakery' }, { name: 'flour' }]
    const attachment = {
      attachment_id: `att_${'f'.repeat(64)}`,
      url: `/api/v1/attachments/att_${'f'.repeat(64)}`,
      mime_type: 'image/png',
      filename: 'ref.png',
      bytes: 6,
    }
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) return Response.json(studio.addons())
      if (graphqlOperation(input, init) === 'PulseGoalsQuery') {
        return Response.json({ data: { goals: { __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0, goals: [] } } })
      }
      if (isKeepersRosterGqlUrl(url, init)) {
        return Response.json(makeKeepersRosterGqlEnvelope({
          keepers: keepers.map(k => ({ ...k, ownership: 'operator' as const })),
        }))
      }
      const path = new URL(url, 'https://dashboard.invalid').pathname
      if (path === '/api/v1/attachments/limits') return Response.json({ data: { max_bytes: 4096, max_video_bytes: 4096 } })
      if (path === '/api/v1/attachments') {
        options?.onUpload?.(init?.body)
        if (options?.uploadGate) await options.uploadGate
        return storedUpload(init, { ...attachment, kind: 'image' })
      }
      if (path === '/api/v1/keepers/chat/stream') {
        const body = JSON.parse(String(init?.body)) as Record<string, unknown>
        options?.onChat?.(body)
        if (options?.chatReply) return options.chatReply()
        return chatResponse([chatFrame(runStarted({ operationId: String(body.request_id), state: 'Queued', queuedCount: 1 }))])
      }
      return await studio.fetch(url, init) ?? Response.json({})
    }))
    return { installation, studio }
  }

  it('renders visible frame labels, overlay sliders, zoom controls, pin toggle, and help on DesignDraft', async () => {
    vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(808)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(800)
    const shots = (fill: string) => [
      makeShot('390', 390, 844, fill),
      makeShot('768', 768, 900, fill),
      makeShot('1440', 1440, 900, fill),
      makeShot('1440 dark', 1440, 900, fill),
    ]
    const { installation } = setupBoard([{
      design: 'slow-bread', brief: '동네 빵집', owner: 'bakery',
      frames: ['390', '768', '1440', '1440 dark'],
      drafts: [aDraft(2, shots('2'), { from: 1 }), aDraft(1, shots('1'))],
      rounds: [],
      pins: [{ id: 1, draft: 2, frame: '390', x: 50, y: 120, mark: 'h1', on: '메뉴', say: '더 크게', at: START }],
    }])
    resetRouterForTests(designDraftLink(installation, 'slow-bread', 2, { frame: '390' }))
    const { container } = render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)

    expect((await screen.findByRole('button', { name: '휴대폰 390' })).textContent).toContain('390')
    expect(screen.getByRole('button', { name: '태블릿 768' }).textContent).toContain('768')
    expect(screen.getByRole('button', { name: '넓은 화면 1440' }).textContent).toContain('1440')
    expect(screen.getByRole('button', { name: '넓은 화면 1440 다크' }).textContent).toContain('1440 다크')

    // Selecting a saved pin opens its drawer; hiding pins via button closes the drawer cleanly.
    fireEvent.click(screen.getByRole('button', { name: '남긴 말: 더 크게' }))
    expect(await screen.findByRole('group', { name: '남긴 말' })).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: '핀 숨기기' }))
    const view = document.querySelector('.db-view')
    expect(view?.getAttribute('data-pins-hidden')).toBe('true')
    await waitFor(() => expect(screen.queryByRole('group', { name: '남긴 말' })).toBeNull())
    fireEvent.keyDown(document.body, { key: 'h', code: 'KeyH' })
    expect(view?.hasAttribute('data-pins-hidden')).toBe(false)

    // Switch to 200% zoom and confirm explicit scale updates sheet dimensions.
    fireEvent.click(screen.getByRole('button', { name: '확대 200%' }))
    expect(screen.getByRole('button', { name: '확대 200%' }).getAttribute('aria-pressed')).toBe('true')
    const primarySheet = container.querySelector<HTMLElement>('figure[data-draft="2"] .db-sheet')!
    const sheetWidth = () => parseFloat(primarySheet.style.width)
    expect(sheetWidth()).toBe(780)

    // A pointer can leave keyboard focus on a button's nearest focusable
    // ancestor. The same key outside this board must leave the zoom alone.
    const room = primarySheet.closest<HTMLElement>('.db-room')!
    container.tabIndex = -1
    container.focus()
    expect(document.activeElement).toBe(container)
    expect(fireEvent.keyDown(container, { key: '=', code: 'Equal' })).toBe(true)
    expect(sheetWidth()).toBe(780)
    room.focus()
    expect(document.activeElement).toBe(room)
    expect(fireEvent.keyDown(room, { key: '=', code: 'Equal' })).toBe(false)
    expect(sheetWidth()).toBe(1560)
    fireEvent.keyDown(room, { key: '-', code: 'Minus' })
    expect(sheetWidth()).toBe(780)

    // Enter overlay comparison mode and verify curtain-wipe clip-path, divider pixel alignment, & onion-skin opacity.
    fireEvent.click(screen.getByRole('button', { name: '겹쳐 비교' }))
    const wipeSlider = await screen.findByRole('slider', { name: '커튼 분할' })
    const opacitySlider = screen.getByRole('slider', { name: '겹침 투명도' })
    fireEvent.change(wipeSlider, { target: { value: '70' } })
    fireEvent.change(opacitySlider, { target: { value: '40' } })
    const layer = document.querySelector<HTMLElement>('.db-overlay-layer')
    expect(layer?.style.clipPath).toMatch(/inset\(0(?:px)? 30% 0(?:px)? 0(?:px)?\)/)
    expect(layer?.style.opacity).toBe('0.4')
    const curtain = document.querySelector<HTMLElement>('.db-curtain-line')
    expect(curtain?.style.left).toBe('546px')

    // Open the help with ? and close with Escape.
    fireEvent.keyDown(document.body, { key: '?', code: 'Slash', shiftKey: true })
    expect(await screen.findByRole('region', { name: '쓰는 법' })).toBeTruthy()
    fireEvent.keyDown(document.body, { key: 'Escape' })
    expect(screen.queryByRole('region', { name: '쓰는 법' })).toBeNull()
  })

  function draftWithReader(): KeptDesign {
    return {
      design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', readers: ['flour'],
      frames: ['390'], drafts: [aDraft(2, [makeShot('390', 390, 844, 'a')])], rounds: [],
      pins: [{ id: 1, draft: 2, frame: '390', x: 32, y: 96, mark: 'header.hero', on: '아침 빵', say: '더 크게', at: START }],
    }
  }

  it('allows selecting a reader Keeper and includes pin mark/on in RevisionRequest', async () => {
    const messages: Record<string, unknown>[] = []
    const { installation } = setupBoard([draftWithReader()], { onChat: body => messages.push(body) })
    resetRouterForTests(designDraftLink(installation, 'slow-bread', 2))
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)

    fireEvent.click(await screen.findByRole('button', { name: '수정 요청' }))
    expect(screen.queryByRole('button', { name: '확대 200%' })).toBeNull()
    const recipient = await screen.findByRole<HTMLSelectElement>('combobox', { name: '받는 Keeper' })
    expect(recipient.value).toBe('')
    await waitFor(() => expect(screen.getByRole<HTMLOptionElement>('option', { name: 'flour' }).disabled).toBe(false))
    expect(screen.getByRole<HTMLButtonElement>('button', { name: '수정 요청 보내기' }).disabled).toBe(true)
    expect(screen.getByRole('checkbox', { name: /header\.hero 「아침 빵」/ })).toBeTruthy()
    fireEvent.change(recipient, { target: { value: 'flour' } })
    const sendButton = screen.getByRole<HTMLButtonElement>('button', { name: '수정 요청 보내기' })
    await waitFor(() => expect(sendButton.disabled).toBe(false))
    fireEvent.click(sendButton)

    await screen.findByText(/서버가 접수했습니다/)
    expect(messages).toHaveLength(1)
    expect(messages[0]?.name).toBe('flour')
    expect(String(messages[0]?.message)).toContain('header.hero 「아침 빵」')
  })

  it('lets the Keeper that gives its opinion in before the request for it goes', async () => {
    const messages: Record<string, unknown>[] = []
    const kept = { ...draftWithReader(), readers: [] as readonly string[] }
    const seen: unknown[] = []
    const { installation } = setupBoard([kept], {
      onChat: (body) => {
        seen.push(kept.readers)
        messages.push(body)
      },
    })
    resetRouterForTests(designDraftLink(installation, 'slow-bread', 2))
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)

    fireEvent.click(await screen.findByRole('button', { name: '수정 요청' }))
    await waitFor(() => expect(screen.getByRole<HTMLOptionElement>('option', { name: /bakery/ }).disabled).toBe(false))
    fireEvent.change(screen.getByLabelText('받는 Keeper'), { target: { value: 'bakery' } })
    fireEvent.click(screen.getByRole('checkbox', { name: /아침 빵/ }))
    // Nothing to say, and nobody to hear: there is no request yet.
    expect(screen.getByRole<HTMLButtonElement>('button', { name: '수정 요청 보내기' }).disabled).toBe(true)
    const critic = screen.getByLabelText<HTMLSelectElement>('의견을 줄 Keeper')
    expect([...critic.options].map(({ value }) => value)).not.toContain('bakery')
    fireEvent.change(critic, { target: { value: 'flour' } })
    // It can change the design from then on, and the person who lets it in is told so.
    const request = within(screen.getByRole('group', { name: '시안 수정 요청' }))
    expect(request.getByRole('status').textContent).toContain('flour')
    fireEvent.click(screen.getByRole('button', { name: '수정 요청 보내기' }))

    await screen.findByText(/서버가 접수했습니다/)
    expect(messages).toMatchObject([{ name: 'bakery', message: expect.stringContaining('flour') }])
    expect(seen).toEqual([['flour']])
  })

  it.each([['paused', [{ name: 'flour', paused: true }]], ['gone', []]] as const)('says when the chosen Keeper is %s, until the person gives up on its opinion', async (_, now) => {
    const messages: Record<string, unknown>[] = []
    const keepers: { name: string; paused?: boolean }[] = [{ name: 'bakery' }, { name: 'flour' }]
    const { installation } = setupBoard([draftWithReader()], { keepers, onChat: body => messages.push(body) })
    resetRouterForTests(designDraftLink(installation, 'slow-bread', 2))
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)

    fireEvent.click(await screen.findByRole('button', { name: '수정 요청' }))
    await waitFor(() => expect(screen.getByRole<HTMLOptionElement>('option', { name: /bakery/ }).disabled).toBe(false))
    fireEvent.change(screen.getByLabelText('받는 Keeper'), { target: { value: 'bakery' } })
    fireEvent.change(screen.getByLabelText('의견을 줄 Keeper'), { target: { value: 'flour' } })
    const request = within(screen.getByRole('group', { name: '시안 수정 요청' }))
    // It is in this design already, so nobody comes in.
    expect(request.queryByRole('status')).toBeNull()
    expect(request.queryByRole('alert')).toBeNull()

    keepers.splice(1, 1, ...now)
    await act(async () => { await loadKeeperRosterSource('listing', 'manual') })
    expect(request.getByRole('alert').textContent).toContain('flour')
    fireEvent.change(screen.getByLabelText('의견을 줄 Keeper'), { target: { value: '' } })
    expect(request.queryByRole('alert')).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: '수정 요청 보내기' }))

    await screen.findByText(/서버가 접수했습니다/)
    expect(messages).toMatchObject([{ name: 'bakery', message: expect.not.stringContaining('flour') }])
  })

  it.each([
    { answer: { status: 'failed_before_effect', result: { code: 'unavailable', message: '저장된 기록을 쓰지 못했습니다.' } },
      notice: '저장된 기록을 쓰지 못했습니다.' },
    { answer: { status: 'confirmed', result: { readers: ['oven'] } }, notice: '명단이 요청한 변경과 일치하지 않습니다' },
  ])('keeps the request when the studio reports $notice', async ({ answer: reply, notice }) => {
    const messages: Record<string, unknown>[] = []
    const { installation, studio } = setupBoard([{ ...draftWithReader(), readers: [] }], { onChat: body => messages.push(body) })
    const answer = studio.fetch.bind(studio)
    vi.spyOn(studio, 'fetch').mockImplementation(async (url, init) => String(init?.body).includes('"kind":"reader"')
      ? Response.json(reply)
      : answer(url, init))
    resetRouterForTests(designDraftLink(installation, 'slow-bread', 2))
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)

    fireEvent.click(await screen.findByRole('button', { name: '수정 요청' }))
    await waitFor(() => expect(screen.getByRole<HTMLOptionElement>('option', { name: /bakery/ }).disabled).toBe(false))
    fireEvent.change(screen.getByLabelText('받는 Keeper'), { target: { value: 'bakery' } })
    fireEvent.change(screen.getByLabelText('의견을 줄 Keeper'), { target: { value: 'flour' } })
    fireEvent.input(screen.getByLabelText('수정할 내용'), { target: { value: '위치를 옮겨 주세요' } })
    fireEvent.click(screen.getByRole('button', { name: '수정 요청 보내기' }))

    const request = within(screen.getByRole('group', { name: '시안 수정 요청' }))
    expect((await request.findByRole('alert')).textContent).toContain(notice)
    expect(messages).toHaveLength(0)
    expect(screen.getByLabelText<HTMLTextAreaElement>('수정할 내용').value).toBe('위치를 옮겨 주세요')
    expect(screen.getByLabelText<HTMLSelectElement>('의견을 줄 Keeper').value).toBe('flour')
  })

  // An independent studio request. The mounted board receives no local
  // signal from this change and has to refresh the design before sending.
  async function removeCritic({ studio, installation }: ReturnType<typeof setupBoard>) {
    const removal = await studio.fetch('/api/v1/lane-addons/operator', { method: 'POST', body: JSON.stringify({
      installation_id: installation, addon_id: 'design-studio',
      arguments: { action: { kind: 'reader', design: 'slow-bread', keeper: 'flour', enabled: false } },
    }) })
    expect(await removal?.json()).toMatchObject({ status: 'confirmed', result: { readers: [] } })
  }

  it('keeps the text, image and choices when another tab removes the critic during upload', async () => {
    vi.spyOn(images, 'readImageDimensions').mockResolvedValue({ width: 390, height: 844 })
    vi.spyOn(images, 'createLocalPreviewUrl').mockReturnValue('blob:revision-ref')
    const messages: Record<string, unknown>[] = []
    const uploads: unknown[] = []
    let finish!: () => void
    const uploadGate = new Promise<void>(resolve => { finish = resolve })
    const kept = { ...draftWithReader(), readers: [] as readonly string[] }
    const seen = setupBoard([kept], { onChat: body => messages.push(body), onUpload: body => uploads.push(body), uploadGate })
    resetRouterForTests(designDraftLink(seen.installation, 'slow-bread', 2))
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${seen.installation} />`)
    fireEvent.click(await screen.findByRole('button', { name: '화면 가져오기' }))
    const file = new File(['screen'], 'ref.png', { type: 'image/png' })
    fireEvent.change(screen.getByLabelText('이미지 선택'), { target: { files: [file] } })
    fireEvent.click(screen.getByRole('button', { name: '가져오기' }))
    await screen.findByRole('button', { name: '참고 화면 변경' })
    fireEvent.click(screen.getByRole('button', { name: '수정 요청' }))
    await waitFor(() => expect(screen.getByRole<HTMLOptionElement>('option', { name: /bakery/ }).disabled).toBe(false))
    fireEvent.change(screen.getByLabelText('받는 Keeper'), { target: { value: 'bakery' } })
    fireEvent.change(screen.getByLabelText('의견을 줄 Keeper'), { target: { value: 'flour' } })
    fireEvent.input(screen.getByLabelText('수정할 내용'), { target: { value: '참고 화면을 보고 고쳐 주세요' } })
    fireEvent.click(screen.getByRole('checkbox', { name: /자료 함께 보내기/ }))
    fireEvent.click(screen.getByRole('button', { name: '수정 요청 보내기' }))
    try {
      await waitFor(() => expect(uploads).toHaveLength(1))
      expect(kept.readers).toEqual(['flour'])
      await removeCritic(seen)
    } finally { finish() }
    const request = within(screen.getByRole('group', { name: '시안 수정 요청' }))
    expect((await request.findByRole('alert')).textContent).toContain('이 디자인의 명단에서 flour을 찾을 수 없습니다')
    expect(messages).toHaveLength(0)
    expect(kept.readers).toEqual([])
    expect(request.getByLabelText<HTMLTextAreaElement>('수정할 내용').value).toBe('참고 화면을 보고 고쳐 주세요')
    expect(request.getByLabelText<HTMLSelectElement>('받는 Keeper').value).toBe('bakery')
    expect(request.getByLabelText<HTMLSelectElement>('의견을 줄 Keeper').value).toBe('flour')
    expect(request.getByRole<HTMLInputElement>('checkbox', { name: /자료 함께 보내기/ }).checked).toBe(true)
  })

  it('checks the original critic again without adding them back when retrying an unknown delivery', async () => {
    const messages: Record<string, unknown>[] = []
    const seen = setupBoard([draftWithReader()], { onChat: body => messages.push(body), chatReply: () => chatResponse([]) })
    resetRouterForTests(designDraftLink(seen.installation, 'slow-bread', 2))
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${seen.installation} />`)
    fireEvent.click(await screen.findByRole('button', { name: '수정 요청' }))
    await waitFor(() => expect(screen.getByRole<HTMLOptionElement>('option', { name: /bakery/ }).disabled).toBe(false))
    fireEvent.change(screen.getByLabelText('받는 Keeper'), { target: { value: 'bakery' } })
    fireEvent.change(screen.getByLabelText('의견을 줄 Keeper'), { target: { value: 'flour' } })
    fireEvent.click(screen.getByRole('button', { name: '수정 요청 보내기' }))
    const retry = await screen.findByRole('button', { name: '같은 요청 다시 보내기' })
    expect(messages).toHaveLength(1)
    await removeCritic(seen)
    fireEvent.click(retry)
    await screen.findByText(/다시 보내지 않았습니다/)
    expect(messages).toHaveLength(1)
    expect(screen.getByRole('button', { name: '같은 요청 다시 보내기' })).toBeTruthy()
  })

  it('tells that the critic came in although the request was lost, until somebody takes it out again', async () => {
    const seen = setupBoard([{ ...draftWithReader(), readers: [] }], { chatReply: () => chatResponse([]) })
    resetRouterForTests(designDraftLink(seen.installation, 'slow-bread', 2))
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${seen.installation} />`)
    fireEvent.click(await screen.findByRole('button', { name: '수정 요청' }))
    await waitFor(() => expect(screen.getByRole<HTMLOptionElement>('option', { name: /bakery/ }).disabled).toBe(false))
    fireEvent.change(screen.getByLabelText('받는 Keeper'), { target: { value: 'bakery' } })
    fireEvent.change(screen.getByLabelText('의견을 줄 Keeper'), { target: { value: 'flour' } })
    fireEvent.click(screen.getByRole('button', { name: '수정 요청 보내기' }))
    const retry = await screen.findByRole('button', { name: '같은 요청 다시 보내기' })
    const request = within(screen.getByRole('group', { name: '시안 수정 요청' }))
    expect(request.getByRole('status').textContent).toContain('flour')
    await removeCritic(seen)
    fireEvent.click(retry)
    await screen.findByText(/다시 보내지 않았습니다/)
    expect(request.queryByRole('status')).toBeNull()
  })

  it('does not repeat an unconfirmed revision to a reader removed from this design', async () => {
    const messages: Record<string, unknown>[] = []
    const { installation } = setupBoard([draftWithReader()], {
      onChat: body => messages.push(body), chatReply: () => chatResponse([]),
    })
    const draft = designDraftLink(installation, 'slow-bread', 2)
    resetRouterForTests(draft)
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)
    fireEvent.click(await screen.findByRole('button', { name: '수정 요청' }))
    await waitFor(() => expect(screen.getByRole<HTMLOptionElement>('option', { name: 'flour' }).disabled).toBe(false))
    fireEvent.change(screen.getByLabelText('받는 Keeper'), { target: { value: 'flour' } })
    fireEvent.click(screen.getByRole('button', { name: '수정 요청 보내기' }))
    const retry = () => screen.getByRole<HTMLButtonElement>('button', { name: '같은 요청 다시 보내기' })
    await waitFor(() => expect(retry().disabled).toBe(false))
    act(() => { navigate(designStoryLink(installation, 'slow-bread')) })
    fireEvent.click(await screen.findByRole('button', { name: 'flour 빼기' }))
    await waitFor(() => expect(screen.queryByRole('button', { name: 'flour 빼기' })).toBeNull())
    act(() => { navigate(draft) })
    fireEvent.click(await screen.findByRole('button', { name: '수정 요청' }))
    expect(retry().disabled).toBe(true)
    fireEvent.click(retry())
    expect(messages).toMatchObject([{ name: 'flour' }])
  })

  it('keeps a revision private until the writer replaces a removed recipient', async () => {
    vi.spyOn(images, 'readImageDimensions').mockResolvedValue({ width: 390, height: 844 })
    vi.spyOn(images, 'createLocalPreviewUrl').mockReturnValue('blob:revision-ref')
    const file = new File(['screen'], 'ref.png', { type: 'image/png' })
    const messages: Record<string, unknown>[] = []
    const uploads: unknown[] = []
    const { installation } = setupBoard([draftWithReader()], {
      onChat: body => messages.push(body),
      onUpload: body => uploads.push(body),
    })
    const draft = designDraftLink(installation, 'slow-bread', 2)
    const send = () => screen.getByRole<HTMLButtonElement>('button', { name: '수정 요청 보내기' })
    const recipient = () => screen.getByRole<HTMLSelectElement>('combobox', { name: '받는 Keeper' })
    resetRouterForTests(draft)
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)

    fireEvent.click(await screen.findByRole('button', { name: '화면 가져오기' }))
    fireEvent.change(screen.getByLabelText('이미지 선택'), { target: { files: [file] } })
    fireEvent.click(screen.getByRole('button', { name: '가져오기' }))
    await screen.findByRole('button', { name: '참고 화면 변경' })
    fireEvent.click(screen.getByRole('button', { name: '수정 요청' }))
    await waitFor(() => expect(screen.getByRole<HTMLOptionElement>('option', { name: 'flour' }).disabled).toBe(false))
    fireEvent.change(recipient(), { target: { value: 'flour' } })
    expect(recipient().value).toBe('flour')
    fireEvent.input(screen.getByLabelText('수정할 내용'), { target: { value: '위치를 옮겨 주세요' } })
    fireEvent.click(screen.getByRole('checkbox', { name: /아침 빵/ }))
    fireEvent.click(screen.getByRole('checkbox', { name: /자료 함께 보내기/ }))
    await waitFor(() => expect(send().disabled).toBe(false))

    act(() => { navigate(designStoryLink(installation, 'slow-bread')) })
    fireEvent.click(await screen.findByRole('button', { name: 'flour 빼기' }))
    await waitFor(() => expect(screen.queryByRole('button', { name: 'flour 빼기' })).toBeNull())
    act(() => { navigate(draft) })
    fireEvent.click(await screen.findByRole('button', { name: '수정 요청' }))
    expect(send().disabled).toBe(true)
    expect(recipient().value).toBe('')
    fireEvent.click(send())
    expect(uploads).toHaveLength(0)
    expect(messages).toHaveLength(0)

    fireEvent.change(recipient(), { target: { value: 'bakery' } })
    await waitFor(() => expect(send().disabled).toBe(false))
    fireEvent.click(send())
    await screen.findByText(/서버가 접수했습니다/)
    expect(uploads).toEqual([file])
    expect(messages).toHaveLength(1)
    expect(messages[0]).toMatchObject({ name: 'bakery', message: expect.stringContaining('위치를 옮겨 주세요') })
    expect(messages[0]?.message).not.toContain('아침 빵')
  })

  it('filters DesignWaiting by searchbox query and status tabs without exposing a textbox role', async () => {
    const shot = [makeShot('390', 390, 844, 'a')]
    const { installation } = setupBoard([
      {
        design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'],
        drafts: [aDraft(1, shot)], rounds: [aRound('slow-bread', 1, { 1: shot }, [1])],
      },
      {
        design: 'game-time', brief: '경기 중계표', owner: 'court', frames: ['390'],
        drafts: [aDraft(1, [], { state: 'drawing' })], rounds: [],
      },
    ])
    resetRouterForTests(designBoardPath(installation))
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)

    const search = await screen.findByRole('searchbox', { name: '디자인 검색' })
    expect(screen.queryByRole('textbox')).toBeNull()

    fireEvent.click(screen.getByRole('tab', { name: '그리는 중' }))
    expect(screen.getByText('game-time')).toBeTruthy()
    expect(screen.queryByText('slow-bread')).toBeNull()

    fireEvent.click(screen.getByRole('tab', { name: '선택 대기' }))
    expect(screen.getByText('slow-bread')).toBeTruthy()
    expect(screen.queryByText('game-time')).toBeNull()

    fireEvent.click(screen.getByRole('tab', { name: '전체' }))
    fireEvent.change(search, { target: { value: 'court' } })
    expect(screen.getByText('game-time')).toBeTruthy()
    expect(screen.queryByText('slow-bread')).toBeNull()

    // Escape clears search unless composing IME, restoring all cards.
    fireEvent.keyDown(search, { key: 'Escape', isComposing: true })
    expect((search as HTMLInputElement).value).toBe('court')
    fireEvent.keyDown(search, { key: 'Escape', keyCode: 229 })
    expect((search as HTMLInputElement).value).toBe('court')
    fireEvent.keyDown(search, { key: 'Escape', isComposing: false })
    expect((search as HTMLInputElement).value).toBe('')
    expect(screen.getByText('slow-bread')).toBeTruthy()

    // Roving tabIndex + Arrow/End/Home wrap navigation on db-filter-tabs.
    const allTab = screen.getByRole('tab', { name: '전체' }) as HTMLButtonElement
    const waitingTab = screen.getByRole('tab', { name: '선택 대기' }) as HTMLButtonElement
    const drawingTab = screen.getByRole('tab', { name: '그리는 중' }) as HTMLButtonElement
    expect(allTab.tabIndex).toBe(0)
    expect(waitingTab.tabIndex).toBe(-1)
    expect(drawingTab.tabIndex).toBe(-1)

    allTab.focus()
    fireEvent.keyDown(allTab, { key: 'ArrowRight', altKey: true })
    expect(document.activeElement).toBe(allTab)
    fireEvent.keyDown(allTab, { key: 'ArrowLeft' })
    expect(document.activeElement).toBe(drawingTab)
    fireEvent.keyDown(drawingTab, { key: 'ArrowRight' })
    expect(document.activeElement).toBe(allTab)
    fireEvent.keyDown(allTab, { key: 'ArrowRight' })
    expect(document.activeElement).toBe(waitingTab)
    fireEvent.keyDown(waitingTab, { key: 'End' })
    expect(document.activeElement).toBe(drawingTab)
    fireEvent.keyDown(drawingTab, { key: 'Home' })
    expect(document.activeElement).toBe(allTab)
  })

  it('renders clickable pin jumps and branching compare links on DesignStory', async () => {
    const shot = [makeShot('1440 dark', 1440, 900, 'a')]
    const { installation } = setupBoard([{
      design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['1440 dark'],
      drafts: [
        aDraft(3, shot, { from: 1, at: START + 120 }),
        aDraft(2, shot, { from: 1, at: START + 60 }),
        aDraft(1, shot, { at: START }),
      ],
      rounds: [],
      pins: [{ id: 1, draft: 3, frame: '1440 dark', x: 20, y: 40, say: '여백 늘려 주세요', at: START + 130 }],
    }])
    resetRouterForTests(designStoryLink(installation, 'slow-bread'))
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)

    const pinLink = await screen.findByRole('link', { name: /시안 3 1440 다크 화면 메모 보기: 여백 늘려 주세요/ })
    expect(pinLink.getAttribute('href')).toBe(`#${designDraftLink(installation, 'slow-bread', 3, { frame: '1440 dark' })}`)

    const siblingCompare = screen.getByRole('link', { name: '형제 시안 2 비교' })
    expect(siblingCompare.getAttribute('href')).toBe(`#${designDraftLink(installation, 'slow-bread', 3, { compare: 2 })}`)
    expect(siblingCompare.closest('.db-branch')?.textContent).toContain('형제 1개')
    const root = screen.getByRole('link', { name: '시안 1 보기' }).closest('li')
    expect(root?.querySelector('.db-branch-badge')?.textContent).toContain('갈래 2개')
    expect(root?.querySelector('.db-branch-link')).toBeNull()

    const parentCompare = screen.getByRole('link', { name: '시안 3 · 시안 1 비교' })
    expect(parentCompare.getAttribute('href')).toBe(`#${designDraftLink(installation, 'slow-bread', 3, { compare: 1 })}`)
  })

  it('attaches a reference link and image in DesignStart and forwards both to send()', async () => {
    vi.spyOn(images, 'readImageDimensions').mockResolvedValue({ width: 390, height: 844 })
    vi.spyOn(images, 'createLocalPreviewUrl').mockReturnValue('blob:start-ref')
    const messages: Record<string, unknown>[] = []
    const uploads: unknown[] = []
    const file = new File(['screen'], 'ref.png', { type: 'image/png' })
    const { installation } = setupBoard([], {
      onChat: body => messages.push(body),
      onUpload: body => uploads.push(body),
    })
    resetRouterForTests(designBoardPath(installation))
    render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)

    fireEvent.click(await screen.findByRole('button', { name: '새 디자인 요청' }))
    await screen.findByRole('option', { name: 'bakery' })
    fireEvent.input(screen.getByRole('textbox', { name: /어떤 화면/ }), { target: { value: '모바일 시간표 화면' } })
    fireEvent.change(screen.getByRole('combobox', { name: '받는 Keeper' }), { target: { value: 'bakery' } })

    fireEvent.click(screen.getByRole('button', { name: '참고 화면 붙이기' }))
    fireEvent.input(screen.getByLabelText('원본 링크'), { target: { value: 'https://example.org/timetable' } })
    fireEvent.change(screen.getByLabelText('이미지 선택'), { target: { files: [file] } })
    fireEvent.click(screen.getByRole('button', { name: '가져오기' }))

    await screen.findByRole('button', { name: '참고 화면 변경' })
    expect(screen.getByText(/ref\.png/)).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: '요청 보내기' }))
    await screen.findByText(/서버가 접수했습니다/)

    expect(uploads).toEqual([file])
    expect(messages).toHaveLength(1)
    expect(String(messages[0]?.message)).toContain('https://example.org/timetable')
    expect(String(messages[0]?.message)).toContain('첨부한 화면도 참고해 주세요.')
  })

  it('scopes ImplementationEditor aria-invalid to malformed URLs while keeping aria-describedby on readback errors', async () => {
    const draft = aDraft(2, [makeShot('390', 390, 844, 'a')])
    const designState: Design = {
      design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', readers: ['flour'],
      drafts: [draft], rounds: [], pins: [], releases: [],
    }
    const known = signal<Known<Design>>({ kind: 'known', value: designState, whole: true })
    const board = {
      line: {
        act: vi.fn(async () => ({ kind: 'lost' as const, say: '응답이 끊겼습니다.', isLate: false })),
      },
      store: {
        readDesign: vi.fn(async () => {}),
        design: () => known,
      },
    } as unknown as Board

    render(html`
      <${ImplementationEditor} board=${board} design="slow-bread" draft=${draft} hidden=${false} onClose=${vi.fn()} />
    `)
    const input = screen.getByLabelText('구현 화면 주소') as HTMLInputElement

    // Local malformed URL sets aria-invalid="true" and links validation alert.
    fireEvent.input(input, { target: { value: 'not-a-url' } })
    expect(input.getAttribute('aria-invalid')).toBe('true')
    const invalidDescribedBy = input.getAttribute('aria-describedby')
    expect(invalidDescribedBy).toBeTruthy()
    expect(document.getElementById(invalidDescribedBy!)?.textContent).toContain('HTTP 또는 HTTPS 주소')

    // Valid URL with transport/readback confirmation failure omits aria-invalid while keeping aria-describedby.
    fireEvent.input(input, { target: { value: 'https://example.org/app' } })
    expect(input.getAttribute('aria-invalid')).toBeNull()
    fireEvent.submit(input.closest('form')!)
    await screen.findByText('응답이 끊겼습니다.')
    expect(input.getAttribute('aria-invalid')).toBeNull()
    const errorDescribedBy = input.getAttribute('aria-describedby')
    expect(errorDescribedBy).toBeTruthy()
    expect(document.getElementById(errorDescribedBy!)?.textContent).toBe('응답이 끊겼습니다.')
  })

  it('deduplicates same-tick double clicks in DesignCases and ignores late replies after unmount', async () => {
    let resolveRead!: (value: { ok: true; value: { kind: 'missing'; lines: readonly string[] } }) => void
    const read = vi.fn(() => new Promise<{ ok: true; value: { kind: 'missing'; lines: readonly string[] } }>((resolve) => {
      resolveRead = resolve
    }))
    const board = { line: { read } } as unknown as Board

    const view = render(html`
      <${DesignCases} board=${board} design="slow-bread" frame="390" side=${{ draft: 2, render: 'r1' }} />
    `)
    const hoverButton = screen.getByRole('button', { name: '포인터 올림' })
    fireEvent.click(hoverButton)
    fireEvent.click(hoverButton)
    expect(read).toHaveBeenCalledTimes(1)

    view.unmount()
    await act(async () => {
      resolveRead({ ok: true, value: { kind: 'missing', lines: [] } })
      await Promise.resolve()
    })
  })

  it('reconciles an unanswered change only against a complete reading of the same design', async () => {
    const page = { design: 'bread', brief: '', lang: 'ko', frames: ['390'], owner: 'bakery',
      readers: ['flour'], drafts: [], rounds: [], pins: [], releases: [] }
    let fault: 'none' | 'wrong' | 'repeat' | 'failed' = 'none'
    let sent = 0
    const line = openLine(async ({ kind }) => {
      if (kind === 'reader') {
        sent++
        return ok({ status: 'unconfirmed' })
      }
      if (fault === 'failed') return ok({ status: 'unconfirmed' })
      return ok({ status: 'confirmed', result: fault === 'repeat' ? { ...page, next_offset: 1 }
        : fault === 'wrong' ? { ...page, design: 'other' } : page })
    })
    const store = openStore(line)
    const change = () => admit({ line, store }, 'bread', 'flour', true)
    // The cached reader list already matches. None of these refreshes certifies it.
    await store.readDesign('bread')
    for (fault of ['failed', 'wrong', 'repeat'] as const) {
      expect(await change()).not.toBeNull()
      expect(store.design('bread').peek()).toMatchObject({ kind: 'known', value: { design: 'bread' }, trouble: expect.any(String) })
    }
    fault = 'none'
    expect(await change()).toBeNull()
    expect(sent).toBe(4)
  })

  it('reads who is in a project where no answer came to letting a Keeper in', async () => {
    const page = { project: '동네 빵집', keepers: ['bakery'], designs: [], foundations: [], parts: [] }
    let comesIn = false
    const line = openLine(async ({ kind, keeper }) => {
      if (kind === 'project') return ok({ status: 'confirmed', result: page })
      if (comesIn) page.keepers = ['bakery', String(keeper)]
      return ok({ status: 'unconfirmed' })
    })
    const store = openStore(line)
    const letIn = () => admitToProject({ line, store }, page.project, 'flour')
    expect(await letIn()).not.toBeNull()
    comesIn = true
    expect(await letIn()).toBeNull()
    expect(store.project(page.project).peek()).toMatchObject({ kind: 'known', value: { keepers: ['bakery', 'flour'] } })
  })

  it('does not certify a refused change from a cached list or a removal which kept the reader', async () => {
    const page = { design: 'bread', brief: '', lang: 'ko', frames: ['390'], owner: 'bakery',
      readers: ['flour'], drafts: [], rounds: [], pins: [], releases: [] }
    const line = openLine(async ({ kind, enabled }) => {
      if (kind === 'design') return ok({ status: 'confirmed', result: page })
      return ok(enabled ? { status: 'failed_before_effect' } : { status: 'confirmed', result: { readers: page.readers } })
    })
    const store = openStore(line)
    await store.readDesign('bread')
    for (const enabled of [true, false]) {
      expect(await admit({ line, store }, 'bread', 'flour', enabled)).not.toBeNull()
      expect(store.design('bread').peek()).toMatchObject({ kind: 'known', value: { readers: ['flour'] } })
    }
  })

  it('deduplicates same-tick clicks, recovers from throws, and prevents repeated Enter in DesignReaders', async () => {
    let rejectAct!: (error: Error) => void
    const actSpy = vi.fn(() => new Promise<never>((_resolve, reject) => {
      rejectAct = reject
    }))
    const design: Design = {
      design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', readers: ['flour'],
      drafts: [], rounds: [], pins: [], releases: [],
    }
    const board = {
      line: { act: actSpy },
      store: { amend: vi.fn(), readDesign: vi.fn(), design: () => signal<Known<Design>>({ kind: 'known', value: design, whole: true }) },
    } as unknown as Board

    render(html`<${DesignReaders} board=${board} design=${design} />`)
    const removeButton = screen.getByRole('button', { name: 'flour 빼기' }) as HTMLButtonElement

    const repeatEnter = createEvent.keyDown(removeButton, { key: 'Enter', repeat: true })
    fireEvent(removeButton, repeatEnter)
    expect(repeatEnter.defaultPrevented).toBe(true)
    expect(actSpy).not.toHaveBeenCalled()

    fireEvent.click(removeButton)
    fireEvent.click(removeButton)
    expect(actSpy).toHaveBeenCalledTimes(1)

    await act(async () => {
      rejectAct(new Error('network reset'))
      await Promise.resolve()
    })
    await screen.findByText('Keeper 권한을 변경하지 못했습니다.')
    expect(removeButton.disabled).toBe(false)
  })

  it('scopes role="alert" to error text and keeps retry buttons outside in TakeCode and SourceButton', async () => {
    const release: Release = {
      version: '1.0.0', draft: 1, kind: 'web', at: START, who: 'bakery',
      chosen: null, tar: 'a'.repeat(64), bytes: 2048,
    }
    let releaseReadCount = 0
    const releaseLine = {
      readIfCurrent: vi.fn(async (kind: string) => {
        if (kind === 'release_files') {
          releaseReadCount += 1
          if (releaseReadCount === 1) return err('파일 목록을 읽지 못했습니다.')
          return ok({
            tar: release.tar, bytes: release.bytes,
            files: [{ path: 'index.html', from: 512, bytes: 10, sha: 'b'.repeat(64), text: true }],
            begin: [],
          })
        }
        return err('파일 본문을 읽지 못했습니다.')
      }),
    } as unknown as Line

    const board = { line: releaseLine } as unknown as Board
    render(html`<${TakeCode} board=${board} design="slow-bread" draft=${1} release=${release} className="db-key" />`)
    fireEvent.click(screen.getByRole('button', { name: '코드 받기' }))
    const listAlert = await screen.findByRole('alert')
    const listRetry = screen.getByRole('button', { name: '다시 시도' })
    expect(listAlert.textContent).toBe('파일 목록을 읽지 못했습니다.')
    expect(listAlert.contains(listRetry)).toBe(false)

    // Retry loads the list and reads its first file; one that fails also keeps its retry button outside role="alert".
    fireEvent.click(listRetry)
    const fileRetry = await screen.findByRole('button', { name: '다시 읽기' })
    const fileAlert = screen.getByRole('alert')
    expect(fileAlert.textContent).toBe('파일 본문을 읽지 못했습니다.')
    expect(fileAlert.contains(fileRetry)).toBe(false)
    fireEvent.click(screen.getByRole('button', { name: '닫기' }))

    let sourceReadCount = 0
    const sourceLine = {
      readIfCurrent: vi.fn(async () => {
        sourceReadCount += 1
        if (sourceReadCount === 1) return err('연결 정보를 읽지 못했습니다.')
        return ok({ revision: 1, view: undefined, behavior: undefined })
      }),
      act: vi.fn(async () => ({ kind: 'refused' as const, say: '연결 저장에 실패했습니다.' })),
    } as unknown as Line

    render(html`
      <${SourceButton} line=${sourceLine} fields=${{ design: 'slow-bread', draft: 1, frame: '390' }} mark="header.hero" name="히어로" />
    `)
    fireEvent.click(screen.getByRole('button', { name: '코드 연결' }))
    const readAlert = await screen.findByRole('alert')
    const readRetry = screen.getByRole('button', { name: '다시 읽기' })
    expect(readAlert.textContent).toBe('연결 정보를 읽지 못했습니다.')
    expect(readAlert.contains(readRetry)).toBe(false)

    // Retry loads editor; a failed save keeps the reload button outside role="alert".
    fireEvent.click(readRetry)
    const viewInput = await screen.findByLabelText('화면 코드')
    fireEvent.input(viewInput, { target: { value: 'https://example.org/view' } })
    fireEvent.click(screen.getByRole('button', { name: '연결 저장' }))
    const saveAlert = await screen.findByRole('alert')
    const reloadButton = screen.getByRole('button', { name: '저장된 주소 다시 읽기' })
    expect(saveAlert.textContent).toBe('연결 저장에 실패했습니다.')
    expect(saveAlert.contains(reloadButton)).toBe(false)
  })
})
