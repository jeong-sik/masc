import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { triggerBlobDownload } from '../../api/attachments'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { VerificationEvidenceFiles } from './verification-evidence-files'

vi.mock(import('../../api/attachments'), async (importOriginal) => ({
  ...(await importOriginal()),
  triggerBlobDownload: vi.fn(),
}))

const SUBMITTED = {
  __typename: 'VerificationEvidenceAvailable',
  items: [
    { __typename: 'VerificationEvidenceNote', content: 'a picture and a log' },
    { __typename: 'VerificationEvidenceBinary', reference: 'shot.png', bytes: 3, sha256: 'a'.repeat(64), format: 'png', body: 'stored' },
    { __typename: 'VerificationEvidenceStoredBody', reference: 'run.log', bytes: 3, sha256: 'b'.repeat(64) },
  ],
}

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  vi.stubGlobal('URL', Object.assign(URL, {
    createObjectURL: vi.fn(() => 'blob:shot'),
    revokeObjectURL: vi.fn(),
  }))
})

afterEach(() => {
  resetAuthStateForTests()
  vi.unstubAllGlobals()
  vi.mocked(triggerBlobDownload).mockClear()
})

/** Answers every request alike and keeps the place of each file asked for. */
function serve(answer: () => Response): (string | null)[] {
  const asked: (string | null)[] = []
  vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
    asked.push(new URL(String(input), window.location.origin).searchParams.get('item_index'))
    return answer()
  })
  return asked
}

const kept = () => Response.json({ ok: true, result: { name: 'kept-name', body_base64: btoa('abc') } })

const show = () => render(html`
  <${VerificationEvidenceFiles} taskId="task-1" verificationId="vr-1" access=${SUBMITTED} />
`)

it('shows a submitted picture', async () => {
  const asked = serve(kept)
  const view = show()

  fireEvent.click(view.getByRole('button', { name: /^shot\.png/ }))

  expect((await screen.findByRole('img', { name: 'kept-name' })).getAttribute('src')).toBe('blob:shot')
  expect(asked).toEqual(['1'])
  expect(triggerBlobDownload).not.toHaveBeenCalled()
})

it('saves any other file under the name the server kept', async () => {
  const asked = serve(kept)
  const view = show()

  fireEvent.click(view.getByRole('button', { name: /^run\.log/ }))

  await waitFor(() => expect(triggerBlobDownload).toHaveBeenCalledTimes(1))
  expect(vi.mocked(triggerBlobDownload).mock.calls[0]?.[1]).toBe('kept-name')
  expect(asked).toEqual(['2'])
})

/** Leaves the view while its one request waits, then answers that request. */
async function leaveBeforeTheAnswer(file: RegExp, answer: Response): Promise<AbortSignal | null | undefined> {
  let signal: AbortSignal | null | undefined
  let settle: (response: Response) => void = () => {}
  const fetched = vi.fn((_input: RequestInfo | URL, init?: RequestInit) => {
    signal = init?.signal
    return new Promise<Response>((resolve) => { settle = resolve })
  })
  vi.stubGlobal('fetch', fetched)
  const view = show()
  fireEvent.click(view.getByRole('button', { name: file }))
  await waitFor(() => expect(fetched).toHaveBeenCalledTimes(1))
  view.unmount()
  settle(answer)
  return signal
}

it('still saves a file when the reader leaves before it arrives', async () => {
  await leaveBeforeTheAnswer(/^run\.log/, kept())

  await waitFor(() => expect(triggerBlobDownload).toHaveBeenCalledTimes(1))
  expect(vi.mocked(triggerBlobDownload).mock.calls[0]?.[1]).toBe('kept-name')
})

it('tells a reader who left that the file could not be read', async () => {
  const before = shellToasts.peek().length
  await leaveBeforeTheAnswer(/^run\.log/, Response.json({ error: 'gone' }, { status: 404 }))

  await waitFor(() => expect(shellToasts.peek()).toHaveLength(before + 1))
  expect(shellToasts.peek().some((toast) => toast.message.includes('run.log'))).toBe(true)
  expect(triggerBlobDownload).not.toHaveBeenCalled()
})

it('drops a picture when the reader leaves before it arrives', async () => {
  const signal = await leaveBeforeTheAnswer(/^shot\.png/, kept())

  expect(signal?.aborted).toBe(true)
  expect(URL.createObjectURL).not.toHaveBeenCalled()
})

it('says which file could not be read and lets the reader ask again', async () => {
  const asked = serve(() => Response.json({ error: 'gone' }, { status: 404 }))
  const view = show()
  const button = () => view.getByRole('button', { name: /^shot\.png/ })

  fireEvent.click(button())
  expect((await view.findByRole('alert')).textContent).toContain('shot.png')

  fireEvent.click(button())
  await waitFor(() => expect(asked).toEqual(['1', '1']))
})
