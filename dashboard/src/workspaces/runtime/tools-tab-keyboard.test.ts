// @vitest-environment jsdom

import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import {
  authSession,
  bumpSessionEpoch,
  observerConnected,
  releaseAllViewStreams,
  resetAuthStateForTests,
  resetObserverStateForTests,
  resetTimeWindowForTests,
  resourceCache,
  startObserverStream,
  stopObserverStream,
} from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { makeSignedInSession } from '../../test-support/auth-session'
import { toolSeriesGqlBody } from '../../test-support/tool-series-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { ToolsTab } from './tools-tab'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

const TOOL_FIXTURES = [
  {
    name: 'beta_tool',
    backendToolName: 'backend_beta',
    description: 'Beta description',
    domain: 'core',
    family: 'ops',
    boundary: 'INTERNAL_CORE',
    usage: { callCount: 50, deferredCount: 0, failureCount: 1, durationObservedCount: 50, p95Ms: 25 },
  },
  {
    name: 'alpha_tool',
    backendToolName: 'backend_alpha',
    description: 'Alpha description',
    domain: 'mcp',
    family: 'ext',
    boundary: 'PUBLIC_MCP',
    usage: { callCount: 10, deferredCount: 0, failureCount: 0, durationObservedCount: 10, p95Ms: 12 },
  },
  {
    name: 'gamma_tool',
    backendToolName: 'backend_gamma',
    description: 'Gamma description',
    domain: 'mcp',
    family: 'ext',
    boundary: 'PUBLIC_MCP',
    usage: { callCount: 100, deferredCount: 0, failureCount: 5, durationObservedCount: 100, p95Ms: 80 },
  },
] as const

const SKILL_FIXTURES = [
  { sourceId: 'local', packageId: 'core', name: 'alpha-skill', contentRevision: 'r1', bodyBytes: 12 },
  { sourceId: 'local', packageId: 'core', name: 'beta-skill', contentRevision: 'r2', bodyBytes: 24 },
  { sourceId: 'local', packageId: 'core', name: 'gamma-skill', contentRevision: 'r3', bodyBytes: 36 },
] as const

function waitingReply() {
  let answer!: (reply: Response) => void
  const request = new Promise<Response>(resolve => { answer = resolve })
  return { request, answer }
}

const skillReference = (name: string, revision: string) => ({
  identity: { name, source_id: 'local', package_id: 'core' },
  content_revision: revision,
})

function skillRead(name: string, revision: string, source = `# ${name}`) {
  return jsonResponse({
    status: 'ready', reference: skillReference(name, revision), source_text: source, access: 'read_write',
  })
}

function skillSave(
  status: 'saved_and_published' | 'unchanged' | 'saved_but_unpublished',
  previous: string,
  current: string,
  name = 'alpha-skill',
  reason = 'catalog unavailable',
) {
  return jsonResponse({
    status, reason,
    preview: { profile: { reference: skillReference(name, current) }, diagnostics: [] },
    ...(status === 'unchanged' ? {} : {
      previous_content_revision: previous, previous_body_root: 'workspace',
      previous_body_path: `.masc/skill-history/${previous}.md`,
    }),
    audit_status: 'audit_call_returned',
  })
}

function installFetchMock(opts?: {
  onSkillRead?: (name: string, revision: string) => void
  skillReadResponse?: (name: string, revision: string) => Response | Promise<Response>
  onSkillSave?: (revision: string, name: string, source: string) => Response | Promise<Response>
  onSkillPreview?: () => Response | Promise<Response>
  alpha?: () => { contentRevision: string; bodyBytes: number }
  /** The `skills` answer in place of the ready catalog. */
  skills?: Record<string, unknown>
}) {
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    const relay = parseGraphqlRequest(url, init)
    const operation = relay?.op ?? null
    if (operation === 'RuntimeToolSeriesQuery') {
      return jsonResponse(toolSeriesGqlBody(relay?.vars))
    }
    if (operation === 'ToolsTabDashboardToolsQuery') {
      return jsonResponse({
        data: {
          dashboardTools: {
            tools: TOOL_FIXTURES,
          },
        },
      })
    }
    if (operation === 'ToolsTabSkillsQuery') {
      const alpha = opts?.alpha?.()
      return jsonResponse({
        data: {
          skills: opts?.skills ?? {
            __typename: 'SkillCatalogReady',
            snapshotRevision: 'rev-1',
            surfaces: SKILL_FIXTURES.map((s, index) => ({
              __typename: 'SkillInstructionSurface',
              reference: {
                identity: {
                  sourceId: s.sourceId,
                  packageId: s.packageId,
                  name: s.name,
                },
                contentRevision: index === 0 && alpha ? alpha.contentRevision : s.contentRevision,
              },
              bodyBytes: index === 0 && alpha ? alpha.bodyBytes : s.bodyBytes,
            })),
            rejections: [],
          },
        },
      })
    }
    if (url.includes('/api/v1/skills/editor/preview')) return opts?.onSkillPreview?.() ?? jsonResponse({})
    if (url.includes('/api/v1/skills/editor/read') || url.includes('/api/v1/skills/editor/save')) {
      const body: unknown = JSON.parse(String(init?.body))
      if (!isRecord(body) || !isRecord(body.reference) || !isRecord(body.reference.identity)) {
        throw new Error('Missing skill reference')
      }
      const revision = String(body.reference.content_revision)
      const name = String(body.reference.identity.name)
      if (url.includes('/api/v1/skills/editor/save')) {
        return opts?.onSkillSave?.(revision, name, String(body.source_text)) ?? jsonResponse({})
      }
      opts?.onSkillRead?.(name, revision)
      return opts?.skillReadResponse?.(name, revision) ?? skillRead(name, revision)
    }
    return jsonResponse({})
  }) as typeof fetch
}

function dispatchWindowKey(
  key: string,
  opts: KeyboardEventInit & { target?: EventTarget | null } = {},
) {
  const { target = document.body, ...init } = opts
  const event = new KeyboardEvent('keydown', {
    key,
    bubbles: true,
    cancelable: true,
    ...init,
  })
  act(() => {
    target?.dispatchEvent(event)
  })
  return event
}

function selectedRowName(container: HTMLElement): string | null {
  const row = container.querySelector<HTMLTableRowElement>('tbody tr[data-selected="true"]')
  if (!row) return null
  return row.querySelector('td')?.textContent?.trim() ?? null
}

describe('ToolsTab keyboard & filter UX', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch
  let originalScrollIntoView: typeof HTMLElement.prototype.scrollIntoView | undefined

  beforeEach(() => {
    originalFetch = globalThis.fetch
    originalScrollIntoView = HTMLElement.prototype.scrollIntoView
    HTMLElement.prototype.scrollIntoView = vi.fn()
    if (typeof (globalThis as Record<string, unknown>).Path2D === 'undefined') {
      class StubPath2D {
        moveTo() {}
        lineTo() {}
        rect() {}
        arc() {}
        closePath() {}
        addPath() {}
      }
      ;(globalThis as Record<string, unknown>).Path2D = StubPath2D
    }
    vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => ({
      save: () => {},
      restore: () => {},
      scale: () => {},
      clearRect: () => {},
      fillRect: () => {},
      strokeRect: () => {},
      beginPath: () => {},
      closePath: () => {},
      moveTo: () => {},
      lineTo: () => {},
      rect: () => {},
      arc: () => {},
      clip: () => {},
      fill: () => {},
      stroke: () => {},
      setLineDash: () => {},
      translate: () => {},
      rotate: () => {},
      fillText: () => {},
      strokeText: () => {},
      measureText: (t: string) => ({ width: t.length * 7 }),
      createLinearGradient: () => ({ addColorStop: () => {} }),
      drawImage: () => {},
      font: '11px monospace',
      fillStyle: '',
      strokeStyle: '',
      lineWidth: 1,
      lineJoin: 'round',
      lineCap: 'butt',
      textAlign: 'left',
      textBaseline: 'alphabetic',
      globalAlpha: 1,
    }) as unknown as CanvasRenderingContext2D)
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
    resetTimeWindowForTests('24h')
    releaseAllViewStreams()
    resourceCache.clearAll()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    releaseAllViewStreams()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    globalThis.fetch = originalFetch
    if (originalScrollIntoView) {
      HTMLElement.prototype.scrollIntoView = originalScrollIntoView
    } else {
      delete (HTMLElement.prototype as { scrollIntoView?: unknown }).scrollIntoView
    }
    vi.restoreAllMocks()
  })

  const openCatalog = () => fireEvent.click(
    [...container.querySelectorAll<HTMLButtonElement>('[role="tab"]')].find((b) => b.textContent?.trim() === '도구 목록')!,
  )

  it('supports 3-step Escape (clear query -> reset boundary -> blur), ignores IME composition, and shows live match count when filtered', async () => {
    installFetchMock()
    render(
      html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    openCatalog()
    await waitFor(() => {
      expect(container.textContent).toContain('alpha_tool')
      expect(container.textContent).toContain('beta_tool')
      expect(container.textContent).toContain('gamma_tool')
    })

    const searchInput = container.querySelector<HTMLInputElement>('input[aria-label="도구 검색"]')!
    const publicMcpBtn = container.querySelector<HTMLButtonElement>('[data-testid="tool-boundary-filter-PUBLIC_MCP"]')!
    const allBtn = container.querySelector<HTMLButtonElement>('[data-testid="tool-boundary-filter-ALL"]')!

    expect(container.querySelector('[data-testid="tools-catalog-match-count"]')).toBeNull()

    // Filter by boundary -> live count appears
    fireEvent.click(publicMcpBtn)
    const countBadge = container.querySelector('[data-testid="tools-catalog-match-count"]')
    expect(countBadge).not.toBeNull()
    expect(countBadge?.getAttribute('role')).toBe('status')
    expect(countBadge?.getAttribute('aria-live')).toBe('polite')
    expect(countBadge?.textContent?.trim()).toBe('2 / 3')
    expect(publicMcpBtn.getAttribute('aria-pressed')).toBe('true')

    // Type search query -> live count narrows to 1 / 3
    searchInput.focus()
    fireEvent.input(searchInput, { target: { value: 'alpha' } })
    expect(searchInput.value).toBe('alpha')
    expect(container.querySelector('[data-testid="tools-catalog-match-count"]')?.textContent?.trim()).toBe('1 / 3')

    // IME composing Escape must be ignored (both isComposing and legacy keyCode 229)
    fireEvent.keyDown(searchInput, { key: 'Escape', isComposing: true })
    expect(searchInput.value).toBe('alpha')
    fireEvent.keyDown(searchInput, { key: 'Escape', keyCode: 229 })
    expect(searchInput.value).toBe('alpha')

    // 1st Escape: clear search query only, keep boundary filter and focus
    fireEvent.keyDown(searchInput, { key: 'Escape' })
    expect(searchInput.value).toBe('')
    expect(publicMcpBtn.getAttribute('aria-pressed')).toBe('true')
    expect(container.querySelector('[data-testid="tools-catalog-match-count"]')?.textContent?.trim()).toBe('2 / 3')
    expect(document.activeElement).toBe(searchInput)

    // 2nd Escape: reset boundary filter to ALL, hide live count, keep focus
    fireEvent.keyDown(searchInput, { key: 'Escape' })
    expect(allBtn.getAttribute('aria-pressed')).toBe('true')
    expect(publicMcpBtn.getAttribute('aria-pressed')).toBe('false')
    expect(container.querySelector('[data-testid="tools-catalog-match-count"]')).toBeNull()
    expect(document.activeElement).toBe(searchInput)

    // 3rd Escape: blur input
    fireEvent.keyDown(searchInput, { key: 'Escape' })
    expect(document.activeElement).not.toBe(searchInput)
  })

  it('navigates DataTable in sorted order with j/k/Home/End/Arrow keys, guards IME/modal/widgets, and opens inspector on Enter', async () => {
    installFetchMock()
    const onInspect = vi.fn()
    render(
      html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${onInspect} />`,
      { container },
    )
    openCatalog()
    await waitFor(() => {
      expect(container.textContent).toContain('gamma_tool')
    })

    // Sort by 호출 수: numeric sort may open asc or desc; verify strict order and reversal
    const sortedNames = () => Array.from(container.querySelectorAll('tbody tr'))
      .map((tr) => tr.querySelector('td')?.textContent?.trim() ?? '')
    const callsHeaderBtn = Array.from(container.querySelectorAll('th button.dtable-sort-btn'))
      .find((b) => b.textContent?.includes('호출 수')) as HTMLButtonElement
    fireEvent.click(callsHeaderBtn)
    await waitFor(() => {
      const order = sortedNames()
      expect([
        ['alpha_tool', 'beta_tool', 'gamma_tool'],
        ['gamma_tool', 'beta_tool', 'alpha_tool'],
      ]).toContainEqual(order)
    })
    const order1 = sortedNames()

    // Reverse sort to prove sortedToolRowsRef updates and persists across selection re-renders
    fireEvent.click(callsHeaderBtn)
    await waitFor(() => {
      expect(sortedNames()).toEqual([...order1].reverse())
    })
    const activeOrder = sortedNames()

    // IME composing KeyJ / keyCode 229 must be ignored
    dispatchWindowKey('j', { code: 'KeyJ', isComposing: true })
    expect(selectedRowName(container)).toBeNull()
    dispatchWindowKey('j', { code: 'KeyJ', keyCode: 229 })
    expect(selectedRowName(container)).toBeNull()

    // Korean 2-beolsik KeyJ (isComposing: false) selects row 0
    dispatchWindowKey('ㅓ', { code: 'KeyJ', isComposing: false })
    expect(selectedRowName(container)).toBe(activeOrder[0])

    // Re-render from selection must NOT reset sorted order: next j moves to activeOrder[1]
    dispatchWindowKey('j', { code: 'KeyJ' })
    expect(selectedRowName(container)).toBe(activeOrder[1])

    // End jumps to last row, k steps up, Home jumps to first row
    dispatchWindowKey('End')
    expect(selectedRowName(container)).toBe(activeOrder[2])
    dispatchWindowKey('k', { code: 'KeyK' })
    expect(selectedRowName(container)).toBe(activeOrder[1])
    dispatchWindowKey('Home')
    expect(selectedRowName(container)).toBe(activeOrder[0])

    // ArrowDown inside .vlist is ignored
    const vlist = document.createElement('div')
    vlist.className = 'vlist'
    container.appendChild(vlist)
    dispatchWindowKey('ArrowDown', { target: vlist })
    expect(selectedRowName(container)).toBe(activeOrder[0])
    vlist.remove()

    // Tablist target and open modal dialog suppress shortcuts
    const tabBtn = container.querySelector('[role="tablist"] button')!
    dispatchWindowKey('j', { code: 'KeyJ', target: tabBtn })
    expect(selectedRowName(container)).toBe(activeOrder[0])

    const modal = document.createElement('div')
    modal.setAttribute('role', 'dialog')
    modal.setAttribute('aria-modal', 'true')
    document.body.appendChild(modal)
    dispatchWindowKey('j', { code: 'KeyJ' })
    expect(selectedRowName(container)).toBe(activeOrder[0])
    modal.remove()

    // ArrowDown moves to activeOrder[1], ArrowUp moves back to activeOrder[0]
    dispatchWindowKey('ArrowDown')
    expect(selectedRowName(container)).toBe(activeOrder[1])
    dispatchWindowKey('ArrowUp')
    expect(selectedRowName(container)).toBe(activeOrder[0])

    // Enter on interactive <summary> must NOT open tool inspector
    const summary = container.querySelector('summary')!
    dispatchWindowKey('Enter', { target: summary })
    expect(onInspect).not.toHaveBeenCalled()

    // Enter on body opens tool inspector drawer for activeOrder[0]
    dispatchWindowKey('Enter')
    expect(onInspect).toHaveBeenCalledTimes(1)
    const payload = onInspect.mock.calls[0]![0]
    expect(payload.title).toBe('도구 관측과 설명')
    expect(payload.kind).toBe('tool-description')
    const drawer = document.createElement('div')
    render(payload.render(), { container: drawer })
    expect(drawer.textContent).toContain(activeOrder[0]!)
  })

  async function openFirstSkill() {
    resetShellStateForTests()
    render(
      html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    fireEvent.click(Array.from(container.querySelectorAll<HTMLButtonElement>('[role="tab"]'))
      .find((b) => b.textContent?.trim() === '스킬')!)
    const skillButtons = () => container.querySelectorAll<HTMLButtonElement>('button[data-skill-key]')
    await waitFor(() => expect(skillButtons()).toHaveLength(3))
    fireEvent.click(skillButtons()[0]!)
    const view = within(container)
    const saveButton = () => view.getByRole<HTMLButtonElement>('button', { name: '저장' })
    const answered = () => waitFor(() => expect(saveButton().disabled).toBe(false))
    const save = async () => {
      fireEvent.click(saveButton())
      await answered()
    }
    const editor = () => view.getByRole<HTMLTextAreaElement>('textbox', { name: 'SKILL.md 원문' })
    const edit = (value: string) => {
      fireEvent.click(view.getByRole('button', { name: '원문' }))
      fireEvent.input(editor(), { target: { value } })
    }
    await answered()
    return { skillButtons, answered, save, saveButton, edit, editor }
  }

  it.each([
    ['saved_and_published', 'mine'],
    ['unchanged', 'r1'],
  ] as const)('keeps the exact %s revision when another writer has already changed the catalog', async (status, accepted) => {
    const inputs: Array<{ revision: string; source: string }> = []
    installFetchMock({
      alpha: () => inputs.length === 0 ? SKILL_FIXTURES[0] : { contentRevision: 'theirs', bodyBytes: 71 },
      onSkillSave: (revision, _name, source) => {
        inputs.push({ revision, source })
        return inputs.length === 1 ? skillSave(status, revision, accepted)
          : jsonResponse({ code: 'revision_conflict', error: 'The file changed' }, 409)
      },
    })
    const { skillButtons, save, edit, editor } = await openFirstSkill()
    if (status === 'saved_and_published') edit('my first edit')
    await save()
    await waitFor(() => expect(skillButtons()[0]!.textContent).toContain('71B'))
    if (status === 'saved_and_published') {
      expect(within(container).getByText('.masc/skill-history/r1.md')).toBeTruthy()
      fireEvent.input(editor(), { target: { value: 'my next edit' } })
    } else {
      expect(within(container).queryByText('.masc/skill-history/r1.md')).toBeNull()
      edit('my next edit')
    }
    await save()
    expect(inputs[1]).toEqual({ revision: accepted, source: 'my next edit' })
    expect(editor().value).toBe('my next edit')
    expect(within(container).getByRole('alert')).toBeTruthy()
  })

  it.each([
    ['another skill', () => skillSave('saved_and_published', 'r1', 'r4', 'beta-skill')],
    ['another predecessor', () => skillSave('saved_and_published', 'other', 'r4')],
    ['a replacement with the same revision', () => skillSave('saved_and_published', 'r1', 'r1')],
    ['an unpublished replacement with the same revision', () => skillSave('saved_but_unpublished', 'r1', 'r1')],
    ['an unchanged revision that moved', () => skillSave('unchanged', 'r1', 'r4')],
  ] as const)('rejects the save receipt for %s without changing the next write', async (_, response) => {
    const inputs: string[] = []
    installFetchMock({ onSkillSave: revision => { inputs.push(revision); return response() } })
    const { save, edit, editor } = await openFirstSkill()
    edit('still mine')
    await save()
    await save()
    expect(inputs).toEqual(['r1', 'r1'])
    expect(editor().value).toBe('still mine')
    expect(within(container).getByRole('alert')).toBeTruthy()
    expect(shellToasts.value.filter(toast => toast.tone === 'success')).toEqual([])
  })

  it('keeps the newer draft and advances only the revision confirmed by a delayed save', async () => {
    const first = waitingReply()
    const inputs: Array<[string, string]> = []
    installFetchMock({
      onSkillSave: (revision, _name, source) => {
        inputs.push([revision, source])
        return inputs.length === 1 ? first.request : skillSave('saved_and_published', revision, 'third')
      },
    })
    const { saveButton, answered, save, edit, editor } = await openFirstSkill()
    edit('first')
    fireEvent.click(saveButton())
    await waitFor(() => expect(inputs).toEqual([['r1', 'first']]))
    fireEvent.input(editor(), { target: { value: 'next draft' } })
    first.answer(skillSave('saved_and_published', 'r1', 'second'))
    await answered()
    expect(editor().value).toBe('next draft')
    await save()
    expect(inputs).toEqual([['r1', 'first'], ['second', 'next draft']])
  })

  it.each([
    ['error', () => jsonResponse({ error: 'read unavailable' }, 503)],
    ['other identity', () => skillRead('alpha-skill', 'r2')],
    ['wrong revision', () => skillRead('beta-skill', 'r1')],
  ] as const)('does not retain a previous Skill’s write access after a read returns %s', async (_, response) => {
    const writes: string[] = []
    installFetchMock({
      skillReadResponse: (name, revision) => name === 'beta-skill' ? response() : skillRead(name, revision),
      onSkillSave: revision => { writes.push(revision); return jsonResponse({}) },
    })
    const { skillButtons, saveButton } = await openFirstSkill()
    fireEvent.click(skillButtons()[1]!)
    await within(container).findByRole('alert')
    expect(saveButton().disabled).toBe(true)
    fireEvent.click(saveButton())
    expect(writes).toEqual([])
    expect(container.querySelector('textarea')).toBeNull()
  })

  it('does not clear another read or its error when the previous save finishes', async () => {
    const saveA = waitingReply()
    const readB = waitingReply()
    const saving = vi.fn(() => saveA.request)
    installFetchMock({
      onSkillSave: saving,
      skillReadResponse: (name, revision) => name === 'beta-skill' ? readB.request : skillRead(name, revision),
    })
    const { saveButton, skillButtons } = await openFirstSkill()
    fireEvent.click(saveButton())
    await waitFor(() => expect(saving).toHaveBeenCalledOnce())
    fireEvent.click(skillButtons()[1]!)
    readB.answer(jsonResponse({ error: 'beta unavailable' }, 503))
    await within(container).findByText(/beta unavailable/)
    await act(async () => { saveA.answer(skillSave('saved_and_published', 'r1', 'alpha-late')) })
    expect(saveButton().disabled).toBe(true)
    expect(within(container).getByRole('alert').textContent).toContain('beta unavailable')
    expect(shellToasts.value.filter(toast => toast.tone === 'success')).toEqual([])
  })

  it('reports a late publication failure under the saved Skill without blocking the next one', async () => {
    const pending = waitingReply()
    const saving = vi.fn(() => pending.request)
    installFetchMock({ onSkillSave: saving })
    const { skillButtons, saveButton, answered } = await openFirstSkill()
    fireEvent.click(saveButton())
    await waitFor(() => expect(saving).toHaveBeenCalledOnce())
    fireEvent.click(skillButtons()[1]!)
    await answered()
    pending.answer(skillSave('saved_but_unpublished', 'r1', 'written'))
    const alert = await within(container).findByRole('alert')
    expect(alert.textContent).toContain('alpha-skill')
    expect(saveButton().disabled).toBe(false)
    fireEvent.click(skillButtons()[0]!)
    await waitFor(() => expect(within(container).queryByRole('alert')).toBeNull())
  })

  it('retains a publication failure when the same revision reopened before the save finished', async () => {
    const pending = waitingReply()
    const saving = vi.fn(() => pending.request)
    installFetchMock({ onSkillSave: saving })
    const { skillButtons, saveButton, answered, edit, editor } = await openFirstSkill()
    fireEvent.click(saveButton())
    await waitFor(() => expect(saving).toHaveBeenCalledOnce())
    fireEvent.click(skillButtons()[0]!)
    await answered()
    edit('a different draft')
    pending.answer(skillSave('saved_but_unpublished', 'r1', 'written'))
    const alert = await within(container).findByRole('alert')
    expect(alert.textContent).toContain('catalog unavailable')
    expect(alert.textContent).toContain('.masc/skill-history/r1.md')
    expect(editor().value).toBe('a different draft')
  })

  it.each([
    [400, 'validation_failed'], [409, 'revision_conflict'], [500, 'previous_body_not_saved'], [500, 'write_failed'],
  ] as const)('keeps a late %s %s submission available without replacing the next editor', async (status, code) => {
    const pending = waitingReply()
    const saving = vi.fn(() => pending.request)
    installFetchMock({ onSkillSave: saving })
    const { skillButtons, saveButton, answered, edit, editor } = await openFirstSkill()
    edit('my unsaved alpha')
    fireEvent.click(saveButton())
    await waitFor(() => expect(saving).toHaveBeenCalledOnce())
    fireEvent.click(skillButtons()[1]!)
    await answered()
    edit('beta continues')
    const history = code === 'write_failed' ? {
      previous_body_root: 'source', previous_body_path: '.masc-skill-history/r1.md', previous_content_revision: 'r1',
    } : {}
    pending.answer(jsonResponse({ code, ...history, error: 'rejected' }, status))
    const view = within(container)
    const summary = await view.findByText(/alpha-skill · 저장을 확인하지 못한 초안/)
    expect(editor().value).toBe('beta continues')
    fireEvent.click(summary)
    const rejected = await view.findByRole<HTMLTextAreaElement>('textbox', { name: 'alpha-skill 저장 요청 원문' })
    expect(rejected.readOnly).toBe(true)
    expect(rejected.value).toBe('my unsaved alpha')
    if (code === 'write_failed') expect(view.getByText('.masc-skill-history/r1.md')).toBeTruthy()
    expect(saveButton().disabled).toBe(false)
    fireEvent.click(view.getByRole('button', { name: '이 초안 닫기' }))
    expect(rejected.isConnected).toBe(false)
    expect(editor().value).toBe('beta continues')
  })

  it('forgets a disconnected submission when the session changes', async () => {
    const pending = waitingReply()
    const saving = vi.fn(async () => {
      await pending.request
      throw new TypeError('connection lost')
    })
    installFetchMock({ onSkillSave: saving })
    const { skillButtons, saveButton, answered, edit } = await openFirstSkill()
    edit('only this workspace')
    fireEvent.click(saveButton())
    await waitFor(() => expect(saving).toHaveBeenCalledOnce())
    fireEvent.click(skillButtons()[1]!)
    await answered()
    pending.answer(jsonResponse({}))
    const view = within(container)
    fireEvent.click(await view.findByText(/alpha-skill · 저장을 확인하지 못한 초안/))
    expect((await view.findByRole<HTMLTextAreaElement>('textbox')).value).toBe('only this workspace')
    await act(async () => { bumpSessionEpoch() })
    expect(container.querySelector('textarea')).toBeNull()
    expect(view.queryByText(/alpha-skill · 저장을 확인하지 못한 초안/)).toBeNull()
  })

  it('removes the open text when editor access itself is forbidden', async () => {
    installFetchMock({ onSkillSave: () => jsonResponse({ code: 'forbidden', error: 'no longer admin' }, 403) })
    const { edit, saveButton } = await openFirstSkill()
    edit('administrator content')
    fireEvent.click(saveButton())
    await waitFor(() => expect(container.querySelector('textarea')).toBeNull())
    expect(within(container).queryByRole('button', { name: '저장' })).toBeNull()
  })

  it('keeps the draft selectable when one source turns read-only, then forgets it on account change', async () => {
    const saveDenied = vi.fn(() => jsonResponse({ code: 'source_read_only', error: 'read only' }, 403))
    installFetchMock({ onSkillSave: saveDenied })
    const { edit, saveButton, editor } = await openFirstSkill()
    edit('keep this text')
    fireEvent.click(saveButton())
    await within(container).findByRole('alert')
    expect(editor().value).toBe('keep this text')
    expect(editor().readOnly).toBe(true)
    expect(saveButton().disabled).toBe(true)
    fireEvent.click(saveButton())
    expect(saveDenied).toHaveBeenCalledOnce()
    await act(async () => { bumpSessionEpoch() })
    expect(container.querySelector('textarea')).toBeNull()
    expect(within(container).queryByRole('alert')).toBeNull()
  })

  it('ignores an old write when the same Skill has been reopened', async () => {
    const older = waitingReply()
    let opened = 0
    const revisions: string[] = []
    installFetchMock({
      skillReadResponse: (name, revision) => skillRead(name, revision, ++opened === 1 ? 'first' : 'reopened'),
      onSkillSave: revision => {
        revisions.push(revision)
        return revisions.length === 1 ? older.request : skillSave('unchanged', revision, revision)
      },
    })
    const { saveButton, skillButtons, answered, save } = await openFirstSkill()
    fireEvent.click(saveButton())
    await waitFor(() => expect(revisions).toEqual(['r1']))
    fireEvent.click(skillButtons()[0]!)
    await answered()
    await act(async () => { older.answer(skillSave('saved_and_published', 'r1', 'late')) })
    await save()
    expect(revisions).toEqual(['r1', 'r1'])
  })

  it('drops a preview once the draft has changed', async () => {
    const pending = waitingReply()
    const preview = vi.fn(() => pending.request)
    installFetchMock({ onSkillPreview: preview })
    const { edit, editor, answered } = await openFirstSkill()
    edit('before')
    fireEvent.click(within(container).getByRole('button', { name: '미리보기 검증' }))
    await waitFor(() => expect(preview).toHaveBeenCalledOnce())
    fireEvent.input(editor(), { target: { value: 'after' } })
    pending.answer(jsonResponse({
      preview: { profile: { reference: skillReference('alpha-skill', 'candidate') }, diagnostics: ['obsolete diagnostic'] },
    }))
    await answered()
    expect(editor().value).toBe('after')
    expect(within(container).queryByText(/obsolete diagnostic/)).toBeNull()
  })

  it('says that a saved Skill is not live until it opens again, and does not put the next save on top of a text nobody has seen', async () => {
    const reason = 'candidate revision was not present after publication'
    const savedOn: string[] = []
    installFetchMock({
      // Another writer changed alpha-skill in between, and the catalog holds that text.
      alpha: () => savedOn.length === 0 ? SKILL_FIXTURES[0] : { contentRevision: 'another-writer', bodyBytes: 9 },
      onSkillSave: (revision) => {
        savedOn.push(revision)
        return savedOn.length === 1
          ? skillSave('saved_but_unpublished', revision, 'written', 'alpha-skill', reason)
          : jsonResponse({ ok: false, code: 'revision_conflict', error: 'SKILL.md changed' }, 409)
      },
    })
    const { skillButtons, answered, save } = await openFirstSkill()
    const notLive = () => Array.from(container.querySelectorAll('[role="alert"]'))
      .find((alert) => alert.textContent?.includes(reason))?.textContent

    await save()
    expect(notLive()).toContain('alpha-skill')
    expect(shellToasts.value.filter((toast) => toast.tone === 'success')).toEqual([])

    await waitFor(() => expect(skillButtons()[0]!.textContent).toContain('9B'))
    await save()
    expect(savedOn).toEqual(['r1', 'r1'])

    // Neither a refused save nor another Skill makes the saved text live. The Skill itself opens only when it is.
    fireEvent.click(skillButtons()[1]!)
    await answered()
    expect(notLive()).toContain('alpha-skill')
    fireEvent.click(skillButtons()[0]!)
    await waitFor(() => expect(container.querySelector('[role="alert"]')).toBeNull())
  })

  it('opens the revision published after a save without replacing the text still in the editor', async () => {
    let frames!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({ start(controller) { frames = controller } })
    const running = startObserverStream({
      fetchImpl: async () => new Response(stream, { headers: observerHeaders }),
      autoReconnect: false,
    })
    try {
      await waitFor(() => expect(observerConnected.value).toBe(true))
      let published = false
      const reads: string[] = []
      installFetchMock({
        alpha: () => published ? { contentRevision: 'republished', bodyBytes: 41 } : SKILL_FIXTURES[0],
        onSkillRead: (_, revision) => reads.push(revision),
        onSkillSave: revision => skillSave('saved_but_unpublished', revision, 'written'),
      })
      const { save, skillButtons, edit, editor } = await openFirstSkill()
      await save()
      await within(container).findByRole('alert')
      edit('keep editing')
      published = true
      frames.enqueue(new TextEncoder().encode('data: {"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"skills"}\n\n'))
      await waitFor(() => expect(skillButtons()[0]!.textContent).toContain('41B'))
      expect(reads).toEqual(['r1'])
      expect(editor().value).toBe('keep editing')
      fireEvent.click(skillButtons()[0]!)
      await waitFor(() => expect(reads).toEqual(['r1', 'republished']))
      await waitFor(() => expect(container.querySelector('[role="alert"]')).toBeNull())
    } finally {
      stopObserverStream()
      await running
    }
  })

  it.each([
    ['lost', () => { throw new TypeError('connection closed') }],
    ['unreadable', () => jsonResponse({})],
    ['a gateway error', () => jsonResponse({}, 502)],
  ] as const)('keeps a draft and reads back the list when the save response is %s', async (_, respond) => {
    const saves: string[] = []
    const reads: string[] = []
    installFetchMock({
      alpha: () => saves.length === 0 ? SKILL_FIXTURES[0] : { contentRevision: 'after-save', bodyBytes: 21 },
      onSkillRead: (_, revision) => reads.push(revision),
      onSkillSave: (revision) => {
        saves.push(revision)
        return respond()
      },
    })
    const { skillButtons, save, edit, editor } = await openFirstSkill()
    edit('text I tried to save')
    await save()
    await waitFor(() => expect(skillButtons()[0]!.textContent).toContain('21B'))
    expect(editor().value).toBe('text I tried to save')
    expect(within(container).getByRole('alert').textContent).toContain('alpha-skill')
    expect(shellToasts.value.filter((toast) => toast.tone === 'success')).toEqual([])
    expect(saves).toEqual(['r1'])
    fireEvent.click(skillButtons()[0]!)
    await waitFor(() => expect(reads).toEqual(['r1', 'after-save']))
    await waitFor(() => expect(container.querySelector('[role="alert"]')).toBeNull())
  })

  it('navigates Skills list with j/k/Home/End/Arrow keys and ignores keystrokes inside textarea editor', async () => {
    const readSkills: string[] = []
    installFetchMock({
      onSkillRead: (name) => readSkills.push(name),
    })

    render(
      html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const skillsTab = Array.from(container.querySelectorAll<HTMLButtonElement>('[role="tab"]'))
      .find((b) => b.textContent?.trim() === '스킬')!
    fireEvent.click(skillsTab)

    await waitFor(() => {
      expect(container.querySelectorAll('button[data-skill-key]')).toHaveLength(3)
    })

    const scrollSpy = HTMLElement.prototype.scrollIntoView as ReturnType<typeof vi.fn>
    scrollSpy.mockClear()

    // j -> alpha-skill
    dispatchWindowKey('j', { code: 'KeyJ' })
    await waitFor(() => expect(readSkills).toEqual(['alpha-skill']))
    expect(scrollSpy).toHaveBeenCalledWith({ block: 'nearest' })

    // j -> beta-skill
    dispatchWindowKey('j', { code: 'KeyJ' })
    await waitFor(() => expect(readSkills).toEqual(['alpha-skill', 'beta-skill']))

    // End -> gamma-skill
    dispatchWindowKey('End')
    await waitFor(() => expect(readSkills).toEqual(['alpha-skill', 'beta-skill', 'gamma-skill']))

    // k -> beta-skill
    dispatchWindowKey('k', { code: 'KeyK' })
    await waitFor(() => expect(readSkills).toEqual(['alpha-skill', 'beta-skill', 'gamma-skill', 'beta-skill']))

    // Home -> alpha-skill
    dispatchWindowKey('Home')
    await waitFor(() => expect(readSkills).toEqual(['alpha-skill', 'beta-skill', 'gamma-skill', 'beta-skill', 'alpha-skill']))

    // Switch SKILL.md viewer to raw textarea editor
    const rawBtn = Array.from(container.querySelectorAll<HTMLButtonElement>('button'))
      .find((b) => b.textContent?.trim() === '원문')!
    fireEvent.click(rawBtn)
    const textarea = await waitFor(() => {
      const el = container.querySelector('textarea')
      expect(el).not.toBeNull()
      return el!
    })
    textarea.focus()

    // Typing / navigation keys inside textarea must NOT hijack skill selection
    const readsBeforeTyping = readSkills.length
    dispatchWindowKey('j', { code: 'KeyJ', target: textarea })
    dispatchWindowKey('k', { code: 'KeyK', target: textarea })
    dispatchWindowKey('ArrowDown', { target: textarea })
    dispatchWindowKey('ArrowUp', { target: textarea })
    dispatchWindowKey('Home', { target: textarea })
    dispatchWindowKey('End', { target: textarea })
    expect(readSkills).toHaveLength(readsBeforeTyping)
  })

  it('does not show a skill catalog the server has not made as an empty one', async () => {
    installFetchMock({ skills: { __typename: 'SkillCatalogUnready', state: 'UNINITIALIZED' } })
    render(
      html`<${RoutedScreen} screen=${ToolsTab} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    fireEvent.click(Array.from(container.querySelectorAll<HTMLButtonElement>('[role="tab"]'))
      .find((b) => b.textContent?.trim() === '스킬')!)

    await waitFor(() => expect(container.querySelector('.wka-card [role="alert"]')).not.toBeNull())
    const card = container.querySelector('.wka-card [role="alert"]')!.closest('.wka-card')!
    expect(card.querySelector('.dtable-absent')).toBeNull()
  })
})
