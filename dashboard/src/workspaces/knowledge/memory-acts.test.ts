// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, canManageWorkspaceContent, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { memoryActAnswer } from '../../test-support/memory-act'
import { MemoryActButtons, MemoryActPanel, useMemoryActs, type MemoryActTarget } from './memory-acts'

const sent = vi.fn<(url: string, body: unknown) => Response>()
const onActed = vi.fn(() => Promise.resolve())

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

it('keeps a direct act busy until the new list of available acts arrives', async () => {
  let finish!: () => void
  const refresh = new Promise<void>(resolve => { finish = resolve })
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
