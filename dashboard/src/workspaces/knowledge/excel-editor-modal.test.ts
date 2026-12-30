// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DOCUMENT_FORMAT_WIRE_MIME, type AttachmentRef } from '../../api/attachments'
import { authSession } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ExcelEditButton } from './excel-edit-button'
import { ExcelEditorModal } from './excel-editor-modal'
import type { PublishEditedCopy } from './hwp-editor-modal'

const EDITOR = 'http://office.localhost:8080'
const CONFIGURATION = { documentType: 'cell', token: 'signed' }
const SHA = 'a'.repeat(64)

function workbook(sha256 = SHA, filename = '예산.xlsx'): AttachmentRef {
  const id = `att_${sha256}`
  return {
    id,
    attachment_id: id,
    sha256,
    url: `/api/v1/attachments/${id}`,
    mime_type: DOCUMENT_FORMAT_WIRE_MIME.xlsx,
    kind: 'document',
    bytes: 9_000,
    filename,
  }
}

const START = 1_798_629_000
const saved = (sha256: string, still_open: boolean, edited_at = START) =>
  ({ edited_at, still_open, saved: sha256, attachment: workbook(sha256, '예산-edited.xlsx') })
const failed = (edited_at: number) =>
  ({ edited_at, still_open: false, failed: 'the editor answered 500 for the saved file' })

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

/** masc, as far as this window sees it. [now] is read again at each request. */
function server({ state = { state: 'ready', editor: EDITOR }, being_edited = true, saves = [] as unknown[] } = {}) {
  const now = { being_edited, saves }
  const fetchImpl = vi.fn<typeof fetch>(async (input) => {
    const { pathname } = new URL(String(input), 'http://localhost')
    if (pathname.endsWith('/office-editor')) return json(state)
    if (pathname.includes('/office-editor/edits/')) {
      return json({ ticket: 'ticket.1', editor: EDITOR, configuration: CONFIGURATION }, 201)
    }
    if (pathname.endsWith('/office-editor/saves/ticket.1')) return json(now)
    return new Response(null, { status: 404 })
  })
  return { now, fetchImpl }
}

function open(fetchImpl: typeof fetch, publishEdited?: PublishEditedCopy) {
  const onClose = vi.fn()
  render(html`<${ExcelEditorModal}
    attachment=${workbook()} onClose=${onClose} publishEdited=${publishEdited} fetchImpl=${fetchImpl} />`)
  return onClose
}

/** What the page in the frame says, or another window that pretends to be it. */
function say(kind: string, detail: unknown = null, from: { source?: unknown; origin?: string } = {}) {
  const frame = screen.getByTestId<HTMLIFrameElement>('excel-editor-frame')
  const event = new Event('message')
  Object.assign(event, { source: frame.contentWindow, origin: EDITOR, data: { kind, detail }, ...from })
  act(() => { window.dispatchEvent(event) })
}

async function edited(fetchImpl: typeof fetch, publishEdited?: PublishEditedCopy) {
  const onClose = open(fetchImpl, publishEdited)
  await screen.findByTestId('excel-editor-frame')
  say('ready')
  say('changed', true)
  return onClose
}
const close = () => fireEvent.click(screen.getByTestId('excel-editor-close-btn'))

beforeEach(() => { authSession.value = makeSignedInSession({ role: 'worker' }) })
afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
})

describe('<ExcelEditorModal>', () => {
  it('gives the signed configuration to the editor and to nobody else', async () => {
    open(server().fetchImpl)
    const frame = await screen.findByTestId<HTMLIFrameElement>('excel-editor-frame')
    expect(new URL(frame.src).origin).toBe(EDITOR)
    expect(frame.getAttribute('sandbox')?.split(' ').sort()).toEqual(['allow-same-origin', 'allow-scripts'])

    const post = vi.spyOn(frame.contentWindow!, 'postMessage').mockImplementation(() => {})
    say('waiting', null, { origin: 'http://elsewhere.example' })
    say('waiting', null, { source: window })
    expect(post).not.toHaveBeenCalled()
    say('waiting')
    expect(post).toHaveBeenCalledExactlyOnceWith({ kind: 'open', config: CONFIGURATION }, EDITOR)
  })

  it('closes at once when nothing was changed', async () => {
    const { fetchImpl } = server()
    const onClose = open(fetchImpl)
    await screen.findByTestId('excel-editor-frame')
    say('ready')
    close()
    expect(onClose).toHaveBeenCalledOnce()
  })

  it('waits for the last save and posts the newest copy once', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const masc = server({ saves: [saved('b'.repeat(64), true)] })
      const publish = vi.fn<PublishEditedCopy>(async () => {})
      const onClose = await edited(masc.fetchImpl, publish)
      close()
      expect(screen.queryByTestId('excel-editor-frame')).toBeNull()
      await screen.findByTestId('excel-editor-saved')
      expect(publish).not.toHaveBeenCalled()

      masc.now.being_edited = false
      masc.now.saves = [...masc.now.saves, saved('c'.repeat(64), false, START + 9)]
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(publish).toHaveBeenCalledOnce()
      expect(publish.mock.calls[0]![0].sha256).toBe('c'.repeat(64))
      expect(onClose).not.toHaveBeenCalled()
      close()
      expect(onClose).toHaveBeenCalledOnce()
    } finally {
      vi.useRealTimers()
    }
  })

  it('stays open while the editor has lost its connection', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const masc = server({ being_edited: false, saves: [saved('b'.repeat(64), false)] })
      const publish = vi.fn<PublishEditedCopy>(async () => {})
      const onClose = await edited(masc.fetchImpl, publish)
      await screen.findByTestId('excel-editor-saved')
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(screen.queryByTestId('excel-editor-frame')).not.toBeNull()
      expect(publish).not.toHaveBeenCalled()
      expect(onClose).not.toHaveBeenCalled()
    } finally {
      vi.useRealTimers()
    }
  })

  it('posts the copy it has when only the same content failed to save again', async () => {
    const publish = vi.fn<PublishEditedCopy>(async () => {})
    const saves = [saved('b'.repeat(64), true), failed(START)]
    await edited(server({ being_edited: false, saves }).fetchImpl, publish)
    close()
    await waitFor(() => expect(publish).toHaveBeenCalledOnce())
    expect(publish.mock.calls[0]![0].sha256).toBe('b'.repeat(64))
    expect(screen.queryByTestId('excel-editor-save-error')).toBeNull()
  })

  it('goes away when the edit ended without a copy', async () => {
    const onClose = await edited(server({ being_edited: false }).fetchImpl)
    expect(onClose).not.toHaveBeenCalled()
    close()
    await waitFor(() => expect(onClose).toHaveBeenCalledOnce())
  })

  it('keeps an older copy off the post while the closing save has failed, and posts the one sent again', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const masc = server({ being_edited: false, saves: [saved('b'.repeat(64), true), failed(START + 9)] })
      const publish = vi.fn<PublishEditedCopy>(async () => {})
      const onClose = await edited(masc.fetchImpl, publish)
      close()
      expect((await screen.findByTestId('excel-editor-save-error')).textContent)
        .toContain('the editor answered 500 for the saved file')
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(publish).not.toHaveBeenCalled()
      expect(onClose).not.toHaveBeenCalled()

      masc.now.saves = [...masc.now.saves, saved('c'.repeat(64), false, START + 9)]
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(publish).toHaveBeenCalledOnce()
      expect(publish.mock.calls[0]![0].sha256).toBe('c'.repeat(64))
      expect(screen.queryByTestId('excel-editor-save-error')).toBeNull()
    } finally {
      vi.useRealTimers()
    }
  })

  it('shows why an edit did not start', async () => {
    open(vi.fn<typeof fetch>(async () => json({ error: 'only .xlsx files open for editing' }, 415)))
    expect((await screen.findByTestId('excel-editor-error')).textContent)
      .toContain('only .xlsx files open for editing')
    expect(screen.queryByTestId('excel-editor-frame')).toBeNull()
  })
})

describe('<ExcelEditButton>', () => {
  const mount = (state: { state: string; editor?: string; detail?: string }) => {
    const { fetchImpl } = server({ state: state as { state: string; editor: string } })
    render(html`<${ExcelEditButton} attachment=${workbook()} fetchImpl=${fetchImpl} />`)
    return fetchImpl
  }

  it('shows nothing where no editor is set up', async () => {
    const fetchImpl = mount({ state: 'not_set_up' })
    await waitFor(() => expect(fetchImpl).toHaveBeenCalled())
    await act(async () => {})
    expect(screen.queryByTestId('dpv-edit-excel-btn')).toBeNull()
  })

  it('cannot be pressed while a setting is wrong, and says which', async () => {
    mount({ state: 'misconfigured', detail: 'MASC_OFFICE_EDITOR_SECRET is not set' })
    const button = await screen.findByTestId<HTMLButtonElement>('dpv-edit-excel-btn')
    expect(button.disabled).toBe(true)
    expect(button.title).toContain('MASC_OFFICE_EDITOR_SECRET')
  })

  it('opens the editing window', async () => {
    mount({ state: 'ready', editor: EDITOR })
    fireEvent.click(await screen.findByTestId('dpv-edit-excel-btn'))
    await screen.findByTestId('excel-editor-frame')
  })
})
