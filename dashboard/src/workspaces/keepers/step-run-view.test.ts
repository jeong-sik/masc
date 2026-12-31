// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { clearWorkspaceMediaCache } from '../../lib/workspace-media-cache'
import { failedAnswer, signInAnswer, signInButton, signInCall } from './browser-run.test-fixture'
import { KeeperChatTab } from './keeper-chat-tab'
import { makeRosterKeeper, setUpKeeperScreens } from './keeper-screens.test-fixture'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import { answerOf, noteCall, noteOutcome } from './mac-run.test-fixture'
import type { KeeperToolCallEntry } from './types'

const png = Uint8Array.from(
  atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='),
  (byte) => byte.charCodeAt(0),
)
const keeper = makeRosterKeeper()
const recorded: KeeperToolCallEntry = {
  keeper: keeper.name, ts: 1, record_kind: 'tool_call', tool: 'masc_browser_interact', duration_ms: 20,
  outcome: 'succeeded', input: signInCall, output: signInAnswer,
}
const json = (body: unknown) => new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })
const pictureOrNothing = (url: string) => (url.includes('/api/v1/attachments/')
  ? new Response(png, { headers: { 'Content-Type': 'image/png' } })
  : json({}))

/** A conversation whose reply made one call, and the two pages of what the call answered.
 *  `rests` are answered instead of the second page, one for each time it is asked for. */
function serveConversation(
  call: Record<string, unknown>, answer: string, isError: boolean, rests: Promise<Response>[] = [],
) {
  const middle = Math.floor(answer.length / 2)
  const reads: number[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    const url = new URL(String(input), 'http://localhost')
    if (url.pathname.endsWith('/chat/history/page')) {
      return json({
        messages: [{ id: 'reply', role: 'assistant', ts: 100, content: '확인했습니다.', blocks: [{ t: 'trace', trace: [call] }] }],
        has_more: false, next_cursor: null,
      })
    }
    if (url.pathname.endsWith('/chat/operations')) return json({ operations: [] })
    if (url.pathname.endsWith('/tool-result')) {
      const offset = Number(url.searchParams.get('offset') ?? '0')
      const end = offset === 0 ? middle : answer.length
      reads.push(offset)
      const rest = offset === 0 ? undefined : rests.shift()
      if (rest) return rest
      return json({
        keeper: keeper.name, execution_id: 'exec-1', state: 'page', source_id: 'a'.repeat(64),
        recorded_bytes: answer.length, is_error: isError,
        page: {
          ok: true, offset, next_offset: end, total_bytes: answer.length, eof: end === answer.length,
          content: answer.slice(offset, end), encoding: 'utf-8',
        },
      })
    }
    return pictureOrNothing(url.pathname)
  }))
  return { reads, middle }
}

describe('a run on screen', () => {
  setUpKeeperScreens()
  beforeEach(() => { vi.stubGlobal('IntersectionObserver', undefined) })
  afterEach(() => {
    cleanup()
    clearWorkspaceMediaCache()
    vi.unstubAllGlobals()
  })

  it('shows each picture at its step and moves through them, pointing at what the clicks hit', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => pictureOrNothing(String(input))))
    const view = render(html`
      <${KeeperToolCallInspector} keeperName=${keeper.name} ownership=${{ kind: 'operator' }} entry=${recorded} />
    `)
    const steps = within(view.getByRole('list', { name: '브라우저 실행 단계' })).getAllByRole('listitem')
    // The last picture names the page that the run ended on, so no line repeats it.
    expect(steps).toHaveLength(signInCall.steps.length)
    const opener = { name: /크게 보기$/ }
    const before = await within(steps[1]!).findByRole('button', opener)
    await within(steps[4]!).findByRole('button', opener)
    expect(within(steps[2]!).queryByRole('button', opener)).toBeNull()
    // A quarter of the way into the part of the page that this picture shows.
    const mark = before.querySelector<HTMLElement>('.media-hotspot-pin--pointer')
    expect([mark?.style.left, mark?.style.top]).toEqual(['25%', '25%'])

    fireEvent.click(before)
    const dialog = within(await view.findByRole('dialog'))
    expect(dialog.getByText('1 / 2')).toBeTruthy()
    fireEvent.click(dialog.getByRole('button', { name: /누르기$/ }))
    expect(dialog.getByTestId('lightbox-hotspot-detail').textContent).toContain(signInButton.element)
    fireEvent.keyDown(window, { key: 'ArrowRight' })
    await waitFor(() => expect(within(view.getByRole('dialog')).getByText('2 / 2')).toBeTruthy())
    expect(within(view.getByRole('dialog')).queryByRole('button', { name: /누르기$/ })).toBeNull()
  })

  it('inspects a run whose input was recorded cut, which only the end of its answer can tell', async () => {
    const { reads, middle } = serveConversation({}, JSON.stringify(signInAnswer), false)
    const entry: KeeperToolCallEntry = {
      ...recorded, execution_id: 'exec-1', input: JSON.stringify(signInCall).slice(0, 40), output: '',
    }
    const view = render(html`
      <${KeeperToolCallInspector} keeperName=${keeper.name} ownership=${{ kind: 'operator' }} entry=${entry} />
    `)
    const run = await view.findByRole('list', { name: '브라우저 실행 단계' })
    expect(within(run).getAllByRole('listitem')).toHaveLength(signInAnswer.completed.length)
    expect(reads).toEqual([0, middle])
  })

  it('reads a failed run to the end of its answer when it is opened, and shows where it stopped', async () => {
    const message = 'no element took the press'
    const { reads, middle } = serveConversation(
      { kind: 'tool', name: 'BrowserInteract', execution_id: 'exec-1', args: signInCall, status: 'err' },
      JSON.stringify(failedAnswer('Browser command failed.', {
        completed: signInAnswer.completed.slice(0, 2), pictures: signInAnswer.pictures.slice(0, 1),
        failure: { index: 2, method: 'mouse.click', message },
      })),
      true,
    )
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const card = await within(view.container).findByTestId<HTMLDetailsElement>('chat-step-run')
    expect(reads).toEqual([])

    card.open = true
    fireEvent(card, new Event('toggle'))
    const line = await within(card).findByText(message)
    expect(reads).toEqual([0, middle])
    const steps = within(card).getAllByRole('listitem')
    expect(steps.map((step) => step.dataset.standing)).toEqual(['done', 'done', 'stopped', 'skipped', 'skipped'])
    expect(steps[2]!.contains(line)).toBe(true)
  })

  it('does not show a run that stopped as one that went well, though its tool answered', async () => {
    const { completed } = noteOutcome
    const whole = answerOf([], { completed, pictures: [] })
    const stopped = answerOf([], {
      completed: completed.slice(0, 2), pictures: [],
      failure: { index: 2, kind: 'fill', message: '[7] text area is disabled' },
    })
    const toneOf = async (answer: object) => {
      serveConversation(
        { kind: 'tool', name: 'mac_run', args: noteCall, status: 'ok', result: JSON.stringify(answer) }, '', false,
      )
      const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      const card = await within(view.container).findByTestId('chat-step-run')
      const tone = card.querySelector<HTMLElement>('summary > .kp-pill')?.dataset.tone
      view.unmount()
      return tone
    }
    expect([await toneOf(whole), await toneOf(stopped)]).toEqual(['ok', 'bad'])
  })

  it('leaves the original open while the rest of it is asked for again', async () => {
    const { reads, middle } = serveConversation(
      { kind: 'tool', name: 'BrowserInteract', execution_id: 'exec-1', args: signInCall, status: 'ok' },
      JSON.stringify(signInAnswer),
      false,
      [Promise.resolve(new Response('unavailable', { status: 404 })), new Promise(() => {})],
    )
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const card = await within(view.container).findByTestId<HTMLDetailsElement>('chat-step-run')
    card.open = true
    fireEvent(card, new Event('toggle'))
    const again = await within(card).findByRole('button', { name: '다시 시도' })
    const original = again.closest('details')
    expect(original).not.toBe(card)
    expect(original?.open).toBe(true)

    fireEvent.click(again)
    await waitFor(() => expect(reads).toEqual([0, middle, middle]))
    expect(original?.open).toBe(true)
  })

  it('says why a refused call ran nothing without opening its record', async () => {
    const message = 'this tab was used after it was read'
    serveConversation(
      { kind: 'tool', name: 'BrowserInteract', execution_id: 'exec-1', args: signInCall, status: 'err' },
      JSON.stringify(failedAnswer(message)),
      true,
    )
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const card = await within(view.container).findByTestId<HTMLDetailsElement>('chat-step-run')
    card.open = true
    fireEvent(card, new Event('toggle'))
    const line = await within(card).findByText(message)
    expect(line.closest('details')).toBe(card)
    expect(card.querySelector<HTMLDetailsElement>('details')?.open).toBe(false)
  })
})
