import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import * as observer from '../../core/observer'
import { html } from '../../lib/html'
import { patchbayPath } from '../../routes/paths'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  isLaneAddonsRelayUrl,
  laneAddonDeclarationRelayData,
  laneAddonDeclarationRelayError,
  laneAddonDeclarationSourcePath,
  laneAddonsRelayData,
} from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { AddonDeclarationRemoval } from './addon-declaration-removal'
import { AddonsTab } from './addons-tab'

const directory = '/cfg/lane-addons'
const declarationUrl = '/api/v1/lane-addons/declaration'
const off = `${directory}/quiz.toml`
const broken = `${directory}/broken.toml`

interface StoredFile { readonly revision: string; readonly installationId: string | null }

describe('removing a declaration', () => {
  /** The declaration folder. The list the server sends is read from it, as a finished configuration pass would. */
  let files: Map<string, StoredFile>
  let sent: Record<string, unknown>[]
  let patchId: string

  const documentOf = (path: string, file: StoredFile) => ({
    file_name: path.slice(directory.length + 1), source_path: path, source_text: `# ${file.revision}\n`,
    source_revision: file.revision, installation_id: file.installationId,
    enabled: file.installationId === null ? null : false, run_id: null, binding: null, validation: { messages: [] },
  })

  const answer = (url: string, init?: RequestInit): Response => {
    if (isLaneAddonsRelayUrl(url)) return Response.json(laneAddonsRelayData({
      configuration: {
        directory, complete: false,
        issues: [
          { source_path: directory, id: null, message: 'folder is unreadable' },
          ...(files.has(broken) ? [{ source_path: broken, id: null, message: 'not TOML' }] : []),
        ],
        declarations: files.has(off)
          ? [{ id: 'quiz', source_path: off, enabled: false, source_revision: files.get(off)!.revision, desired_revision: 'worker',
              application: { kind: 'inactive' } }]
          : [],
      },
      instances: [], rows: [], coverage: [],
    }))
    if (url === '/api/v1/lane-addons/impact?installation_id=quiz') {
      return Response.json({
        installation_id: 'quiz', source_revision: files.get(off)?.revision, desired_revision: 'worker',
        complete: false,
        items: [
          { kind: 'tool', name: 'quiz_start', detail: null, effect: 'provided' },
          { kind: 'patch', name: patchId, detail: null, effect: 'dependent' },
          { kind: 'storage', name: 'quiz-history', detail: null, effect: 'retained' },
        ],
      })
    }
    const declPath = laneAddonDeclarationSourcePath(url, init)
    if (declPath !== null) {
      const file = files.get(declPath)
      return file === undefined
        ? Response.json(laneAddonDeclarationRelayError('NOT_FOUND', 'declaration file is absent'))
        : Response.json(laneAddonDeclarationRelayData(documentOf(declPath, file)))
    }
    if (url === declarationUrl) {
      const body = JSON.parse(String(init?.body)) as Record<string, unknown>
      sent.push(body)
      const path = `${directory}/${String(body.file_name)}`
      const current = documentOf(path, files.get(path)!)
      if (body.expected_source_revision !== current.source_revision) {
        return Response.json({ error: 'declaration source changed', code: 'revision_conflict', current }, { status: 409 })
      }
      files.delete(path)
      return Response.json({
        document: current, write: { state: 'removed', durability: 'durable', detail: null }, application: 'pending_reconciliation',
      })
    }
    if (url === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
    if (url === '/api/v1/lane-addons/subscriptions') return Response.json({ source_revision: null, reader_states: [], subscriptions: [] })
    return Response.json({})
  }

  beforeEach(() => {
    resetAuthStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    files = new Map([
      [off, { revision: 'quiz-1', installationId: 'quiz' }],
      [broken, { revision: 'broken-1', installationId: null }],
    ])
    sent = []
    patchId = 'first-patch'
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => answer(String(input), init)))
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
    resetShellStateForTests()
    resetAuthStateForTests()
  })

  const open = () => render(html`<${RoutedScreen} screen=${AddonsTab} subroute="addons" onInspect=${vi.fn()} onNavigate=${vi.fn()} />`)
  const refusedRow = (path: string) => screen.queryAllByTestId('addon-rack-refused').find((row) => row.title === path)
  const places = {
    'a module that is off': { path: off, find: () => screen.queryByTestId('addon-declaration') },
    'a file the server does not load': { path: broken, find: () => refusedRow(broken) ?? null },
  }
  const shown = async (find: () => HTMLElement | null) => within(await waitFor(() => {
    const place = find()
    expect(place).not.toBeNull()
    return place!
  }))
  type Place = Awaited<ReturnType<typeof shown>>
  const press = async (place: Place) => {
    fireEvent.click(place.getByTestId('addon-declaration-remove'))
    const dialog = within(await place.findByRole('alertdialog'))
    await waitFor(() => expect(dialog.getByTestId<HTMLButtonElement>('addon-declaration-remove-go').disabled).toBe(false))
    return dialog
  }

  it('reads current connections before removal and keeps the file if the operator cancels', async () => {
    open()
    const place = await shown(places['a module that is off'].find)
    await screen.findByRole('link', { name: patchId })
    patchId = 'new-patch'
    const dialog = await press(place)
    expect(dialog.getByRole('link', { name: patchId }).getAttribute('href')).toBe('#' + patchbayPath(patchId))
    expect(dialog.getByText('quiz_start').closest('[data-effect]')?.getAttribute('data-effect')).toBe('provided')
    expect(dialog.getByText('quiz-history').closest('[data-effect]')?.getAttribute('data-effect')).toBe('retained')
    expect(dialog.getByRole('status')).toBeTruthy()
    fireEvent.click(dialog.getByText('취소'))
    expect(sent).toEqual([])
    expect(files.has(off)).toBe(true)
  })

  it('does not reuse a detail request started before the confirmation', async () => {
    let finish!: () => void
    const wait = new Promise<void>(resolve => { finish = resolve })
    const serve = globalThis.fetch
    let held = false
    globalThis.fetch = async (input, init) => {
      if (!held && String(input).startsWith('/api/v1/lane-addons/impact?')) {
        held = true
        const earlier = answer(String(input), init)
        await wait
        return earlier
      }
      return serve(input, init)
    }
    open()
    const place = await shown(places['a module that is off'].find)
    await waitFor(() => expect(held).toBe(true))
    const original = patchId
    patchId = 'newer-route'
    const dialog = await press(place)
    expect(dialog.getByRole('link', { name: patchId })).toBeTruthy()
    await act(async () => finish())
    expect(dialog.queryByRole('link', { name: original })).toBeNull()
    expect(sent).toEqual([])
  })

  it('keeps focus where the operator put it when a peer changes', async () => {
    const target = { installation_id: 'quiz', source_revision: 'quiz-1', desired_revision: 'worker' }
    const view = (wiring: string) => html`
      <div>
        <input aria-label="예약" />
        <${AddonDeclarationRemoval} sourcePath=${off} installationId="quiz" impactTarget=${target}
          impactKey=${wiring} disabled=${false} onRemoved=${vi.fn()} />
      </div>`
    const { container, rerender } = render(view('initial'))
    const dialog = await press(within(container))
    expect(document.activeElement).toBe(dialog.getByText('취소'))
    const input = screen.getByLabelText('예약')
    input.focus()
    patchId = 'changed-route'
    rerender(view('changed'))
    await dialog.findByRole('link', { name: patchId })
    expect(document.activeElement).toBe(input)
    expect(sent).toEqual([])
  })

  it.each([
    { dataset: 'patchbay' },
    { dataset: 'dashboard_observation', topic: 'scheduled_automation' },
  ])('updates an open confirmation on $dataset without accepting a new file', async notice => {
    const listeners = new Set<observer.ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(listener => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    open()
    const place = await shown(places['a module that is off'].find)
    const dialog = await press(place)
    const previous = patchId
    expect(dialog.getByRole('link', { name: previous })).toBeTruthy()
    let release!: () => void
    const waiting = new Promise<void>(resolve => { release = resolve })
    const serve = globalThis.fetch
    globalThis.fetch = async (input, init) => {
      if (String(input).startsWith('/api/v1/lane-addons/impact?')) await waiting
      return serve(input, init)
    }
    patchId = 'rewired'
    const data = { type: 'workspace_dataset_changed', ...notice }
    act(() => {
      for (const listener of [...listeners]) listener({ id: null, event: 'message', data, raw: JSON.stringify(data) })
    })
    const confirm = () => dialog.getByTestId<HTMLButtonElement>('addon-declaration-remove-go')
    await waitFor(() => expect(confirm().disabled).toBe(true))
    expect(dialog.queryByRole('link', { name: previous })).toBeNull()
    fireEvent.click(confirm())
    expect(sent).toEqual([])
    await act(async () => release())
    await dialog.findByRole('link', { name: patchId })
    expect(confirm().disabled).toBe(false)
    files.set(off, { revision: 'quiz-2', installationId: 'quiz' })
    fireEvent.click(confirm())
    await place.findByRole('alert')
    expect(sent.map(body => body.expected_source_revision)).toEqual(['quiz-1'])
    expect(files.has(off)).toBe(true)
  })

  it('does not borrow the connection list after the file changes but the installation name stays', async () => {
    open()
    const place = await shown(places['a module that is off'].find)
    await screen.findByRole('link', { name: patchId })
    files.set(off, { revision: 'quiz-2', installationId: 'quiz' })
    const dialog = await press(place)
    expect(dialog.getByRole('status')).toBeTruthy()
    expect(dialog.queryByRole('link')).toBeNull()
    expect(sent).toEqual([])
  })

  it.each(Object.entries(places))('deletes the file of %s at the revision that was read, once confirmed', async (_, { path, find }) => {
    open()
    const place = await shown(find)
    fireEvent.click((await press(place)).getByText('취소'))
    expect(place.queryByRole('alertdialog')).toBeNull()
    expect(document.activeElement).toBe(place.getByTestId('addon-declaration-remove'))
    expect(sent).toEqual([])

    const { file_name, source_revision } = documentOf(path, files.get(path)!)
    const dialog = await press(place)
    expect(dialog.getByText(file_name)).toBeTruthy()
    fireEvent.click(dialog.getByTestId('addon-declaration-remove-go'))
    // The list is read again, so what stood for the file is gone from the page.
    await waitFor(() => expect(find()).toBeNull())
    expect(sent).toEqual([{ mode: 'remove', file_name, expected_source_revision: source_revision }])
    expect(files.size).toBe(1)
  })

  it('deletes nothing when the file changed after it was read, and starts from the new text on the next press', async () => {
    open()
    const place = await shown(places['a module that is off'].find)
    const dialog = await press(place)
    files.set(off, { revision: 'quiz-2', installationId: 'quiz' })
    fireEvent.click(dialog.getByTestId('addon-declaration-remove-go'))
    await place.findByRole('alert')
    expect(place.queryByRole('alertdialog')).toBeNull()
    expect(files.has(off)).toBe(true)

    fireEvent.click((await press(place)).getByTestId('addon-declaration-remove-go'))
    await waitFor(() => expect(files.has(off)).toBe(false))
    expect(sent.map((body) => body.expected_source_revision)).toEqual(['quiz-1', 'quiz-2'])
  })

  it('does not confirm a removal with a receipt for another revision', async () => {
    const removed = vi.fn()
    const fetch = globalThis.fetch
    globalThis.fetch = async (input, init) => {
      const response = await fetch(input, init)
      if (String(input) !== declarationUrl || init?.method !== 'POST') return response
      const receipt = await response.json()
      return Response.json({ ...receipt, document: { ...receipt.document, source_revision: 'other-revision' } })
    }
    const place = render(html`<${AddonDeclarationRemoval} sourcePath=${off} installationId="quiz"
      disabled=${false} onRemoved=${removed} />`)
    fireEvent.click(place.getByTestId('addon-declaration-remove'))
    fireEvent.click(await place.findByTestId('addon-declaration-remove-go'))
    await place.findByRole('alert')
    expect(removed).not.toHaveBeenCalled()
    expect(sent).toEqual([{ mode: 'remove', file_name: 'quiz.toml', expected_source_revision: 'quiz-1' }])
  })

  it('asks for nothing when the file now holds another installation', async () => {
    open()
    const place = await shown(places['a module that is off'].find)
    files.set(off, { revision: 'other-1', installationId: 'other' })
    fireEvent.click(place.getByTestId('addon-declaration-remove'))
    await place.findByRole('alert')
    expect(place.queryByRole('alertdialog')).toBeNull()
    expect(sent).toEqual([])
  })

  it('says that the file is already gone when the list still names it', async () => {
    open()
    const place = await shown(places['a file the server does not load'].find)
    files.delete(broken)
    fireEvent.click(place.getByTestId('addon-declaration-remove'))
    expect((await place.findByRole('alert')).textContent).toContain('이미 없습니다')
    expect(place.queryByRole('alertdialog')).toBeNull()
  })

  it('offers no removal for a folder that cannot be read', async () => {
    open()
    const row = await shown(() => refusedRow(directory) ?? null)
    expect(row.queryByTestId('addon-declaration-remove')).toBeNull()
  })

  it('offers no removal to a session that is not an admin', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    open()
    await shown(() => refusedRow(broken) ?? null)
    expect(screen.getByRole('button', { name: /quiz/ })).toBeTruthy()
    expect(screen.queryByTestId('addon-declaration-remove')).toBeNull()
  })
})
