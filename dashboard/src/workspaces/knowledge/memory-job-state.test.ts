// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { memoryActAnswer } from '../../test-support/memory-act'
import { MemoryJobState } from './memory-job-state'
import type { LibrarianWriterRow, LibrarianWriters } from './types'

const keeper = (name: string, over: Partial<LibrarianWriterRow> = {}): LibrarianWriterRow => ({
  keeper: name, state: 'idle', level: 'OK', alarms: [], backlog: 'CAUGHT_UP', hasLane: true, stopReason: null, availableActs: [],
  snapshotSha: null, snapshotBytes: null, snapshotFault: null, ...over,
})

const sent = vi.fn<(url: string, body: unknown) => Response>()
const onActed = vi.fn(() => Promise.resolve(true))

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  sent.mockReset().mockImplementation((url, body) => Response.json(memoryActAnswer(url, body, { store: 'open' })))
  onActed.mockClear()
  vi.stubGlobal('fetch', vi.fn<typeof fetch>((url, init) => Promise.resolve(sent(String(url), JSON.parse(String(init?.body))))))
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

/** The rows of the table in the order they are drawn, without the head. */
function show(...keepers: readonly LibrarianWriterRow[]) {
  const writers: LibrarianWriters = { errorCount: 0, warnCount: 0, keepers }
  render(html`<${MemoryJobState} writers=${writers} fresh=${true} onActed=${onActed} />`)
  return screen.getAllByRole('row').slice(1)
}

it('puts the Keepers that wait for a person first, and offers only what the server would do now', () => {
  const rows = show(
    keeper('calm'),
    keeper('tired', { state: 'resting', availableActs: ['resume'] }),
    keeper('broken', { state: 'stopped', level: 'ERROR', alarms: ['E1'], backlog: 'NO_OPEN_STORE', hasLane: null, availableActs: ['resume', 'adopt'], snapshotSha: 'sha-1', snapshotBytes: 10 }),
  )
  expect(rows.map((row) => ['broken', 'tired', 'calm'].find((name) => row.textContent?.includes(name)))).toEqual(['broken', 'tired', 'calm'])
  expect(rows.map((row) => row.querySelectorAll('.kn-actions button').length)).toEqual([2, 1, 0])
})

it('does not offer to take a memory file there is none of', () => {
  const [row] = show(keeper('broken', { state: 'stopped', level: 'ERROR', alarms: ['E1'], backlog: 'NO_OPEN_STORE', hasLane: null, availableActs: ['adopt'], snapshotFault: 'absent' }))
  expect(row!.querySelector('.kn-actions button')).toBeNull()
})

it('asks for what an act has to name, and sends that for the Keeper of the row', async () => {
  const [row] = show(keeper('stuck', { state: 'refused_at_bottom', level: 'ERROR', alarms: ['E2'], backlog: 'PENDING', hasLane: true, availableActs: ['skip_item'] }))
  fireEvent.click(row!.querySelector('.kn-actions button')!)
  expect(sent).not.toHaveBeenCalled()

  const form = document.querySelector('form')!
  const field = (name: string) => form.elements.namedItem(name) as HTMLInputElement
  expect(field('turnLog').required).toBe(true)
  fireEvent.change(field('turnLog'), { target: { value: 'log-7' } })
  fireEvent.change(field('line'), { target: { value: '42' } })
  fireEvent.submit(form)

  await waitFor(() => expect(onActed).toHaveBeenCalledOnce())
  expect(sent.mock.calls).toEqual([[
    expect.stringContaining('/keepers/stuck/memory/act'),
    { action: 'skip_item', target: { kind: 'unreadable_unit', turn_log: 'log-7', line: 42 } },
  ]])
  expect(document.querySelector('form')).toBeNull()
})

it('keeps the form and says why when the server refuses', async () => {
  sent.mockImplementation(() => Response.json({ ok: false, keeper: 'stuck', action: 'skip_line', code: 'not_the_faulted_line' }, { status: 409 }))
  const [row] = show(keeper('stuck', { state: 'resting', availableActs: ['skip_line'] }))
  fireEvent.click(row!.querySelector('.kn-actions button')!)
  const form = document.querySelector('form')!
  fireEvent.change(form.elements.namedItem('offset') as HTMLInputElement, { target: { value: '128' } })
  fireEvent.submit(form)
  expect(await screen.findByRole('alert')).toBeTruthy()
  expect(within(form).getByDisplayValue('128')).toBeTruthy()
  expect(onActed).not.toHaveBeenCalled()
})
