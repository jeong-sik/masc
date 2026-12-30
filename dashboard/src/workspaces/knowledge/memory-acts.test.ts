// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, canManageWorkspaceContent, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { dismissShellToast, shellToasts } from '../../shell/shell-state'
import { memoryActAnswer } from '../../test-support/memory-act'
import { MemoryActButtons, MemoryActPanel, useMemoryActs, type MemoryActTarget } from './memory-acts'

const sent = vi.fn<(url: string, body: unknown) => Response>()
const onActed = vi.fn(() => Promise.resolve(true))

function Stuck({ target }: { readonly target: MemoryActTarget }) {
  const acts = useMemoryActs({ canAct: canManageWorkspaceContent, onActed })
  return html`<${MemoryActPanel} acts=${acts} /><${MemoryActButtons} acts=${acts} target=${target} />`
}

/** Opens the one act the Keeper is offered. */
function choose(target: MemoryActTarget) {
  render(html`<${Stuck} target=${target} />`)
  fireEvent.click(screen.getByRole('button'))
}

function fill(values: Readonly<Record<string, string>>) {
  const form = document.querySelector('form')!
  for (const [name, value] of Object.entries(values)) {
    fireEvent.change(form.elements.namedItem(name) as HTMLInputElement, { target: { value } })
  }
  fireEvent.submit(form)
}

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  sent.mockReset()
  onActed.mockClear()
  vi.stubGlobal('fetch', vi.fn<typeof fetch>((url, init) => Promise.resolve(sent(String(url), JSON.parse(String(init?.body))))))
})

afterEach(() => {
  cleanup()
  for (const toast of shellToasts.peek()) dismissShellToast(toast.id)
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

it('asks for the hash of the memory file where the screen has not read it', async () => {
  sent.mockImplementation((url, body) => Response.json(memoryActAnswer(url, body, { store: 'open' })))
  choose({ keeper: 'moon', acts: ['adopt'], file: { kind: 'not_read' } })
  expect(sent).not.toHaveBeenCalled()
  fill({ observed: 'a1b2' })
  await waitFor(() => expect(onActed).toHaveBeenCalledOnce())
  expect(sent.mock.calls[0]![1]).toEqual({ action: 'adopt', observed: 'a1b2' })
})

it('sends one POST for two submissions in one turn and accepts a correction after refusal', async () => {
  sent.mockImplementationOnce(() => Response.json({
    ok: false, keeper: 'moon', action: 'adopt', code: 'snapshot_mismatch',
  }, { status: 409 }))
  sent.mockImplementation((url, body) => Response.json(memoryActAnswer(url, body, { store: 'open' })))
  choose({ keeper: 'moon', acts: ['adopt'], file: { kind: 'not_read' } })
  const form = document.querySelector('form')!
  act(() => {
    fill({ observed: 'a1b2' })
    fireEvent.submit(form)
  })
  await screen.findByRole('alert')
  expect(sent).toHaveBeenCalledOnce()
  expect(onActed).not.toHaveBeenCalled()
  expect(form.isConnected).toBe(true)
  fill({ observed: 'c3d4' })
  await waitFor(() => expect(onActed).toHaveBeenCalledOnce())
  expect(sent.mock.calls.map(([, body]) => body)).toEqual([
    { action: 'adopt', observed: 'a1b2' },
    { action: 'adopt', observed: 'c3d4' },
  ])
  expect(screen.queryByRole('alert')).toBeNull()
})

it.each([
  ['open', 'success'],
  ['booting', 'info'],
] as const)('reports the actual %s state after applying recovery', async (store, tone) => {
  sent.mockImplementation((url, body) => Response.json(memoryActAnswer(url, body, { store })))
  choose({ keeper: 'moon', acts: ['resume'], file: { kind: 'not_read' } })
  await waitFor(() => expect(onActed).toHaveBeenCalledOnce())
  expect(shellToasts.peek().map(t => t.tone)).toEqual([tone])
  expect(sent).toHaveBeenCalledOnce()
})

it('refreshes after the writer disappeared without reporting a successful restart', async () => {
  sent.mockImplementation((url, body) => Response.json(memoryActAnswer(url, body, { store: 'no_writer' })))
  choose({ keeper: 'moon', acts: ['resume'], file: { kind: 'not_read' } })
  await screen.findByRole('alert')
  expect(onActed).toHaveBeenCalledOnce()
  expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(false)
})

it.each([
  { status: 202, replace: {} },
  { status: 200, replace: { keeper: 'other' } },
  { status: 200, replace: { action: 'resume' } },
  { status: 200, replace: { ok: false } },
  { status: 200, replace: { store: 'stopped', stopped: ' ' } },
  { status: 200, replace: { stopped: 'store_stopped_raised' } },
  { status: 200, replace: { code: 'snapshot_mismatch' } },
])('keeps the requested action and argument after an unconfirmed receipt %j', async ({ status, replace }) => {
  sent.mockImplementation((url, body) => Response.json({
    ...memoryActAnswer(url, body, { store: 'open' }), ...replace,
  }, { status }))
  choose({ keeper: 'moon', acts: ['adopt'], file: { kind: 'not_read' } })
  fill({ observed: 'abcd' })
  await screen.findByRole('alert')
  expect(screen.getByDisplayValue('abcd')).toBeTruthy()
  expect(onActed).not.toHaveBeenCalled()
  expect(shellToasts.peek()).toHaveLength(0)
  expect(sent).toHaveBeenCalledOnce()
})

it('never shows the turn log of a refusal for another Keeper', async () => {
  sent.mockImplementation(() => Response.json({
    ok: false, keeper: 'other', action: 'skip_item', code: 'not_the_head',
    now: { kind: 'unreadable_unit', turn_log: 'unrelated', line: 42 },
  }, { status: 409 }))
  choose({ keeper: 'moon', acts: ['skip_item'], file: { kind: 'not_read' } })
  fill({ turnLog: 'my-log', line: '12' })
  expect((await screen.findByRole('alert')).textContent).not.toContain('unrelated')
  expect(screen.getByDisplayValue('my-log')).toBeTruthy()
  expect(onActed).not.toHaveBeenCalled()
})

it('distinguishes a confirmed recovery from failure to reload and never submits it again', async () => {
  sent.mockImplementation((url, body) => Response.json(memoryActAnswer(url, body, { store: 'open' })))
  onActed.mockRejectedValueOnce(new Error('offline'))
  choose({ keeper: 'moon', acts: ['adopt'], file: { kind: 'not_read' } })
  fill({ observed: 'abcd' })
  await screen.findByRole('alert')
  expect(document.querySelector('form')).toBeNull()
  expect(shellToasts.peek().map(t => t.tone)).toEqual(['warning'])
  expect(sent).toHaveBeenCalledOnce()
  expect(onActed).toHaveBeenCalledOnce()
})

it('keeps a direct act busy until the new list of available acts arrives', async () => {
  let finish!: () => void
  const refresh = new Promise<boolean>(resolve => { finish = () => resolve(true) })
  onActed.mockReturnValueOnce(refresh)
  sent.mockImplementation((url, body) => Response.json(memoryActAnswer(url, body, { store: 'open' })))
  const target: MemoryActTarget = { keeper: 'moon', acts: ['resume'], file: { kind: 'not_read' } }
  render(html`<${Stuck} target=${target} />`)
  const button = screen.getByRole('button') as HTMLButtonElement
  act(() => {
    button.click()
    button.click()
  })
  await waitFor(() => expect(onActed).toHaveBeenCalledOnce())
  expect(button.disabled).toBe(true)
  fireEvent.click(button)
  expect(sent).toHaveBeenCalledOnce()
  await act(async () => { finish() })
  expect(button.disabled).toBe(false)
  fireEvent.click(button)
  await waitFor(() => expect(onActed).toHaveBeenCalledTimes(2))
  expect(sent).toHaveBeenCalledTimes(2)
})

it('says so when the memory stopped again after an act the server took', async () => {
  sent.mockImplementation((url, body) => Response.json(memoryActAnswer(url, body, { store: 'stopped', stopped: 'store_stopped_new_reason' })))
  choose({ keeper: 'moon', acts: ['resume'], file: { kind: 'not_read' } })
  expect((await screen.findByRole('alert')).textContent).toContain('store_stopped_new_reason')
  expect(onActed).toHaveBeenCalledOnce()
})

it('names the place it is stuck at now when the one sent has been passed', async () => {
  sent.mockImplementation(() => Response.json({
    ok: false, keeper: 'moon', action: 'skip_item', code: 'not_the_head', now: { kind: 'unreadable_unit', turn_log: 'log-8', line: 512 },
  }, { status: 409 }))
  choose({ keeper: 'moon', acts: ['skip_item'], file: { kind: 'not_read' } })
  fill({ turnLog: 'log-7', line: '42' })
  const alert = await screen.findByRole('alert')
  expect(alert.textContent).toContain('log-8')
  expect(alert.textContent).toContain('512')
  expect(onActed).not.toHaveBeenCalled()
})
