// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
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
function server({
  state = { state: 'ready', editor: EDITOR }, being_edited = true, closings = 0, saves = [] as unknown[],
  trial = (): Response | Promise<Response> => json({ features: [], gone: [] }),
  edit = () => json({ ticket: 'ticket.1', editor: EDITOR, configuration: CONFIGURATION }, 201),
} = {}) {
  const now = { being_edited, closings, saves }
  const fetchImpl = vi.fn<typeof fetch>(async (input) => {
    const { pathname } = new URL(String(input), 'http://localhost')
    if (pathname.endsWith('/office-editor')) return json(state)
    if (pathname.endsWith(`/office-editor/trials/${SHA}`)) return trial()
    if (pathname.includes('/office-editor/edits/')) return edit()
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
  say('changed', false)
  return onClose
}
const close = () => fireEvent.click(screen.getByTestId('excel-editor-close-btn'))
/** The frame goes once masc has said how often the editor closed before. */
async function closeForGood() {
  close()
  await waitFor(() => expect(screen.queryByTestId('excel-editor-frame')).toBeNull())
}
/** The editor's server tells masc that nobody is there any more. */
function hearItClose(now: { being_edited: boolean; closings: number; saves: unknown[] }, ...saves: unknown[]) {
  Object.assign(now, { being_edited: false, closings: now.closings + 1, saves: [...now.saves, ...saves] })
}

beforeEach(() => { authSession.value = makeSignedInSession({ role: 'worker' }) })
afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
})

const edits = (fetchImpl: ReturnType<typeof server>['fetchImpl']) =>
  fetchImpl.mock.calls.filter(([input]) => String(input).includes('/office-editor/edits/')).length

describe('<ExcelEditorModal>', () => {
  it('opens nothing until the person accepts what a save loses', async () => {
    const { fetchImpl } = server({
      trial: () => json({
        features: [{ feature: 'names', had: 9, lost: 7, examples: [['_xlnm.Print_Titles', 'S!$1:$1']] }],
        gone: ['pivotTableDefinition16'],
      }),
    })
    open(fetchImpl)
    const told = await screen.findByTestId('excel-save-losses')
    for (const text of ['9개 중 7개', '_xlnm.Print_Titles · S!$1:$1', '그 밖에 6개', 'pivotTableDefinition16']) {
      expect(told.textContent).toContain(text)
    }
    expect(edits(fetchImpl)).toBe(0)

    fireEvent.click(screen.getByTestId('excel-editor-accept'))
    await screen.findByTestId('excel-editor-frame')
    expect(edits(fetchImpl)).toBe(1)
  })

  it('says that nobody could tell, and lets the person go on', async () => {
    const { fetchImpl } = server({ trial: () => json({ error: 'document renderer image is not installed' }, 503) })
    const onClose = open(fetchImpl)
    const warning = await screen.findByTestId('excel-editor-warning')
    expect(warning.textContent).toContain('document renderer image is not installed')
    expect(edits(fetchImpl)).toBe(0)
    close()
    expect(onClose).toHaveBeenCalledOnce()
    fireEvent.click(screen.getByTestId('excel-editor-accept'))
    await screen.findByTestId('excel-editor-frame')
  })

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

  it('keeps the editor until it has sent the last change', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const masc = server()
      const publish = vi.fn<PublishEditedCopy>(async () => {})
      const onClose = await edited(masc.fetchImpl, publish)
      say('changed', true)
      close()
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(screen.queryByTestId('excel-editor-frame')).not.toBeNull()

      say('changed', false)
      await waitFor(() => expect(screen.queryByTestId('excel-editor-frame')).toBeNull())
      hearItClose(masc.now, saved('c'.repeat(64), false, START + 9))
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(publish).toHaveBeenCalledOnce()
      expect(onClose).not.toHaveBeenCalled()
    } finally {
      vi.useRealTimers()
    }
  })

  it('lets a person leave an editor that never sends the last change', async () => {
    const onClose = await edited(server().fetchImpl)
    say('changed', true)
    close()
    expect(screen.queryByTestId('excel-editor-frame')).not.toBeNull()
    close()
    expect(onClose).toHaveBeenCalledOnce()
  })

  it('shows what the editor complains of while it waits for the last change', async () => {
    await edited(server().fetchImpl)
    say('changed', true)
    say('error', { errorCode: -8, errorDescription: 'The document security token has expired.' })
    close()
    expect(screen.getByTestId('excel-editor-trouble').textContent).toContain('token has expired')

    say('error', { errorCode: -20, errorDescription: 'The connection is lost.' })
    expect(screen.getByTestId('excel-editor-trouble').textContent).toContain('connection is lost')
    screen.getByTestId('excel-editor-frame')
  })

  it('waits for the last save and posts the newest copy once', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const masc = server({ saves: [saved('b'.repeat(64), true)] })
      const publish = vi.fn<PublishEditedCopy>(async () => {})
      const onClose = await edited(masc.fetchImpl, publish)
      await closeForGood()
      await screen.findByTestId('excel-editor-saved')
      expect(publish).not.toHaveBeenCalled()

      hearItClose(masc.now, saved('c'.repeat(64), false, START + 9))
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

  it('keeps the post result visible while publishing the finished copy', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const masc = server()
      let finish!: () => void
      const publish = vi.fn<PublishEditedCopy>(() => new Promise<void>((resolve) => { finish = resolve }))
      const onClose = await edited(masc.fetchImpl, publish)
      await closeForGood()
      hearItClose(masc.now, saved('c'.repeat(64), false, START + 9))
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(publish).toHaveBeenCalledOnce()
      expect(screen.getByTestId<HTMLButtonElement>('excel-editor-close-btn').disabled).toBe(true)
      fireEvent.keyDown(window, { key: 'Escape' })
      expect(onClose).not.toHaveBeenCalled()
      await act(async () => finish())
      close()
      expect(onClose).toHaveBeenCalledOnce()
    } finally {
      vi.useRealTimers()
    }
  })

  it('stays open while the editor has lost its connection', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const masc = server({ being_edited: false, closings: 1, saves: [saved('b'.repeat(64), false)] })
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

  it('waits for one more closing when the connection was lost before the last change', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const masc = server({ being_edited: false, closings: 1, saves: [saved('b'.repeat(64), false)] })
      const publish = vi.fn<PublishEditedCopy>(async () => {})
      const onClose = await edited(masc.fetchImpl, publish)
      await closeForGood()
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(publish).not.toHaveBeenCalled()
      expect(onClose).not.toHaveBeenCalled()

      hearItClose(masc.now, saved('c'.repeat(64), false, START + 9))
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(publish).toHaveBeenCalledOnce()
      expect(publish.mock.calls[0]![0].sha256).toBe('c'.repeat(64))
    } finally {
      vi.useRealTimers()
    }
  })

  it('posts the copy it has when only the same content failed to save again', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const masc = server({ saves: [saved('b'.repeat(64), true)] })
      const publish = vi.fn<PublishEditedCopy>(async () => {})
      await edited(masc.fetchImpl, publish)
      await closeForGood()
      hearItClose(masc.now, failed(START))
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(publish).toHaveBeenCalledOnce()
      expect(publish.mock.calls[0]![0].sha256).toBe('b'.repeat(64))
      expect(screen.queryByTestId('excel-editor-save-error')).toBeNull()
    } finally {
      vi.useRealTimers()
    }
  })

  it('goes away when the edit ended without a copy', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const masc = server()
      const onClose = await edited(masc.fetchImpl)
      await closeForGood()
      expect(onClose).not.toHaveBeenCalled()
      hearItClose(masc.now)
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(onClose).toHaveBeenCalledOnce()
    } finally {
      vi.useRealTimers()
    }
  })

  it('says that a file takes long and still opens it', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      open(server().fetchImpl)
      await screen.findByTestId('excel-editor-frame')
      say('waiting')
      expect(screen.queryByRole('button', { name: '다시 시도' })).toBeNull()
      await act(() => vi.advanceTimersByTimeAsync(60_000))
      screen.getByRole('button', { name: '다시 시도' })
      say('ready')
      expect(screen.queryByRole('button', { name: '다시 시도' })).toBeNull()
      expect(screen.queryByTestId('excel-editor-error')).toBeNull()
      screen.getByTestId('excel-editor-frame')
    } finally {
      vi.useRealTimers()
    }
  })

  it('shows what the editor complains of and keeps the file open', async () => {
    await edited(server().fetchImpl)
    say('error', { errorCode: -8, errorDescription: 'The document security token has expired.' })
    expect(screen.getByTestId('excel-editor-trouble').textContent).toContain('token has expired')
    screen.getByTestId('excel-editor-frame')
  })

  it('keeps an older copy off the post while the closing save has failed, and posts the one sent again', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const masc = server({ saves: [saved('b'.repeat(64), true)] })
      const publish = vi.fn<PublishEditedCopy>(async () => {})
      const onClose = await edited(masc.fetchImpl, publish)
      await closeForGood()
      hearItClose(masc.now, failed(START + 9))
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect((await screen.findByTestId('excel-editor-save-error')).textContent)
        .toContain('the editor answered 500 for the saved file')
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(publish).not.toHaveBeenCalled()
      expect(onClose).not.toHaveBeenCalled()

      hearItClose(masc.now, saved('c'.repeat(64), false, START + 9))
      await act(() => vi.advanceTimersByTimeAsync(5_000))
      expect(publish).toHaveBeenCalledOnce()
      expect(publish.mock.calls[0]![0].sha256).toBe('c'.repeat(64))
      expect(screen.queryByTestId('excel-editor-save-error')).toBeNull()
    } finally {
      vi.useRealTimers()
    }
  })

  it('stops at once when the page may not frame the editor', async () => {
    open(server().fetchImpl)
    await screen.findByTestId('excel-editor-frame')
    const refuse = (effectiveDirective: string, blockedURI: string) => act(() => {
      document.dispatchEvent(Object.assign(new Event('securitypolicyviolation'), { effectiveDirective, blockedURI }))
    })
    refuse('img-src', `${EDITOR}/picture.png`)
    refuse('frame-src', 'http://elsewhere.example/')
    expect(screen.queryByTestId('excel-editor-frame')).not.toBeNull()
    refuse('frame-src', `${EDITOR}/web-apps/apps/api/documents/masc.html`)
    expect(screen.queryByTestId('excel-editor-frame')).toBeNull()
  })

  it('shows why the file may not be edited, and tries the save again when asked', async () => {
    let answers = () => json({ error: 'only .xlsx files open for editing' }, 415)
    const { fetchImpl } = server({ trial: () => answers() })
    open(fetchImpl)
    const refused = await screen.findByTestId('excel-editor-error')
    expect(refused.textContent).toContain('only .xlsx files open for editing')
    expect(screen.queryByTestId('excel-editor-accept')).toBeNull()
    expect(edits(fetchImpl)).toBe(0)

    answers = () => json({ features: [], gone: [] })
    fireEvent.click(within(refused).getByRole('button'))
    await screen.findByTestId('excel-editor-frame')
  })

  it('opens at once for a person who does not wait for the trial, and hears no late answer', async () => {
    let answer: (told: Response) => void = () => {}
    const { fetchImpl } = server({ trial: () => new Promise<Response>((resolve) => { answer = resolve }) })
    open(fetchImpl)
    fireEvent.click(await screen.findByTestId('excel-editor-skip-trial'))
    await screen.findByTestId('excel-editor-frame')
    await act(async () => { answer(json({ features: [], gone: ['pivotTableDefinition16'] })) })
    expect(screen.queryByTestId('excel-editor-warning')).toBeNull()
    expect(edits(fetchImpl)).toBe(1)
  })

  it('shows why an accepted edit did not start', async () => {
    const { fetchImpl } = server({ edit: () => json({ error: 'the editor is not set up' }, 503) })
    open(fetchImpl)
    expect((await screen.findByTestId('excel-editor-error')).textContent).toContain('the editor is not set up')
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
    mount({ state: 'misconfigured', detail: 'dashboard.office_editor_secret_file is not set in runtime.toml' })
    const button = await screen.findByTestId<HTMLButtonElement>('dpv-edit-excel-btn')
    expect(button.disabled).toBe(true)
    expect(button.title).toContain('dashboard.office_editor_secret_file')
  })

  it('asks again when masc did not answer, and shows no button until it does', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const masc = server()
      let down = true
      const fetchImpl = vi.fn<typeof fetch>(async (...asked) => {
        if (down) throw new TypeError('Failed to fetch')
        return masc.fetchImpl(...asked)
      })
      render(html`<${ExcelEditButton} attachment=${workbook()} fetchImpl=${fetchImpl} />`)
      await waitFor(() => expect(fetchImpl).toHaveBeenCalled())
      await act(async () => {})
      expect(screen.queryByTestId('dpv-edit-excel-btn')).toBeNull()
      down = false
      await act(() => vi.advanceTimersByTimeAsync(30_000))
      expect(screen.getByTestId<HTMLButtonElement>('dpv-edit-excel-btn').disabled).toBe(false)
    } finally {
      vi.useRealTimers()
    }
  })

  it('opens the editing window', async () => {
    mount({ state: 'ready', editor: EDITOR })
    fireEvent.click(await screen.findByTestId('dpv-edit-excel-btn'))
    await screen.findByTestId('excel-editor-frame')
  })
})
