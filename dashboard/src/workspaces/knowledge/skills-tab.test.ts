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
  resourceCache,
  startObserverStream,
  stopObserverStream,
} from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { SkillsTab } from './skills-tab'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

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
    preview: { reference: skillReference(name, current) },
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
  onWhoami?: () => Promise<Response>
  alpha?: () => { contentRevision: string; bodyBytes: number }
  /** The `skills` answer in place of the ready catalog. */
  skills?: Record<string, unknown>
}) {
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (url === '/api/v1/auth/whoami' && opts?.onWhoami) return opts.onWhoami()
    if (parseGraphqlRequest(url, init)?.op === 'SkillsTabQuery') {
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
            shadows: [],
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

describe('Knowledge › Skills', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch
  let originalScrollIntoView: typeof HTMLElement.prototype.scrollIntoView | undefined

  beforeEach(() => {
    originalFetch = globalThis.fetch
    originalScrollIntoView = HTMLElement.prototype.scrollIntoView
    HTMLElement.prototype.scrollIntoView = vi.fn()
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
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

  const openScreen = () => render(
    html`<${RoutedScreen} screen=${SkillsTab} subroute="skills" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    { container },
  )

  it('lists the Skills for a member, who cannot open or edit one', async () => {
    const reads: string[] = []
    installFetchMock({ onSkillRead: name => reads.push(name) })
    authSession.value = makeSignedInSession({ role: 'worker' })
    openScreen()
    await waitFor(() => expect(container.querySelectorAll('button[data-skill-key]')).toHaveLength(3))
    const first = container.querySelector<HTMLButtonElement>('button[data-skill-key]')!
    expect(first.disabled).toBe(true)
    fireEvent.click(first)
    dispatchWindowKey('j', { code: 'KeyJ' })
    expect(reads).toEqual([])
    expect(within(container).queryByRole('button', { name: '저장' })).toBeNull()
    expect(within(container).queryByRole('button', { name: '마켓플레이스' })).toBeNull()
    act(() => { authSession.value = makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' }) })
    expect(within(container).queryByRole('button', { name: '마켓플레이스' })).toBeNull()
  })

  it('only inspects the active source and filters its real selection by metadata or package without reading bodies', async () => {
    const bodies: string[] = []
    installFetchMock({ onSkillRead: name => bodies.push(name) })
    const fallback = globalThis.fetch
    const endpoint = '/api/v1/skills/marketplaces'
    const inventory = [
      { provider: 'codex', label: 'catalog', path: '/home/user/catalog' },
      { provider: 'antigravity', label: 'empty', path: '/home/user/empty' },
    ]
    const requests: string[] = []
    const writes: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === endpoint && init?.method === 'POST') {
        writes.push(JSON.parse(String(init.body)))
        return jsonResponse({ revision: 'updated', published: null, warnings: [] })
      }
      if (url === endpoint) {
        requests.push('list')
        return jsonResponse({ revision: 'base', registered: [], discovered: inventory, warnings: [] })
      }
      if (url === endpoint + '/inspect') {
        const provider = JSON.parse(String(init?.body)).provider
        requests.push(provider)
        return jsonResponse({ title: 'catalog', warnings: [], plugins: provider === 'antigravity' ? [] : [
          { name: 'tool-id', display_name: 'Workshop', description: 'Draw in layers', state: 'available',
            reason: null, packages: ['paint', 'color-picker'] },
          { name: 'files', state: 'available', reason: null, packages: ['archive'] },
          { name: 'cloud', state: 'remote', reason: 'Remote', packages: [] },
        ] })
      }
      return fallback(input, init)
    })
    openScreen()
    const view = within(container)
    await view.findByText('alpha-skill')
    expect(requests).toEqual([])
    fireEvent.click(view.getByRole('button', { name: '마켓플레이스' }))
    const tool = await view.findByRole<HTMLInputElement>('checkbox', { name: 'tool-id' })
    const search = view.getByRole('searchbox')
    expect(requests).toEqual(['list', 'codex'])
    expect(view.queryByRole('list', { name: '포함된 스킬 폴더' })).toBeNull()
    fireEvent.input(search, { target: { value: 'layers' } })
    await waitFor(() => expect(view.queryByRole('checkbox', { name: 'files' })).toBeNull())
    fireEvent.click(tool)
    fireEvent.input(search, { target: { value: 'archive' } })
    await view.findByRole('checkbox', { name: 'files' })
    expect(view.queryByRole('checkbox', { name: 'tool-id' })).toBeNull()
    fireEvent.input(search, { target: { value: 'Workshop' } })
    expect((await view.findByRole<HTMLInputElement>('checkbox', { name: 'tool-id' })).checked).toBe(true)
    fireEvent.click(view.getByRole('button', { name: '변경 취소' }))
    fireEvent.click(view.getByRole('button', { name: /Antigravity.*empty/ }))
    await view.findByRole('button', { name: '다시 확인' })
    expect(view.queryByRole('button', { name: '출처만 등록' })).toBeNull()
    expect(requests).toEqual(['list', 'codex', 'antigravity'])
    expect(writes).toEqual([])
    expect(bodies).toEqual([])
  })

  const warnsBeforeLeaving = () => {
    const event = new Event('beforeunload', { cancelable: true })
    window.dispatchEvent(event)
    return event.defaultPrevented
  }

  it('restores an unsaved marketplace selection with its original revision and clears it on account change', async () => {
    installFetchMock()
    const fallback = globalThis.fetch
    const api = '/api/v1/skills/marketplaces'
    const saves: unknown[] = []
    const first = waitingReply()
    let revision = 'base'
    const read = { provider: 'claude', label: 'team', path: '/home/author/team' }
    const selected = { provider: 'codex', label: 'tools', path: '/home/author/tools' }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === api && init?.method === 'POST') {
        saves.push(JSON.parse(String(init.body)))
        return jsonResponse({ code: 'revision_conflict', error: 'Changed' }, 409)
      }
      if (String(input) === api) return jsonResponse({
        revision, registered: [], discovered: [read, selected], warnings: [],
      })
      if (String(input) === api + '/inspect') {
        if (JSON.parse(String(init?.body)).path === read.path) return first.request
        return jsonResponse({ title: 'tools', warnings: [], plugins: [
          { name: 'draw', state: 'available', reason: null, packages: ['drawing'] },
        ] })
      }
      return fallback(input, init)
    })
    openScreen()
    const view = within(container)
    fireEvent.click(await view.findByRole('button', { name: '마켓플레이스' }))
    fireEvent.click(await view.findByRole('button', { name: /Codex.*tools/ }))
    const plugin = await view.findByRole<HTMLInputElement>('checkbox', { name: 'draw' })
    fireEvent.click(plugin)
    await act(async () => first.answer(jsonResponse({ title: 'team', warnings: [], plugins: [] })))
    render(null, { container })
    expect(warnsBeforeLeaving()).toBe(true)
    revision = 'elsewhere'
    openScreen()
    const restored = await view.findByRole<HTMLInputElement>('checkbox', { name: 'draw' })
    expect(restored.checked).toBe(true)
    fireEvent.click(view.getByRole('button', { name: '등록하고 연결' }))
    await waitFor(() => expect(view.getByRole('alert').textContent).toContain('설정이 변경되었습니다'))
    expect(saves).toEqual([{
      expected_revision: 'base', action: 'register', id: 'codex-tools',
      provider: 'codex', path: selected.path, plugins: ['draw'],
    }])
    expect(restored.checked).toBe(true)
    expect(warnsBeforeLeaving()).toBe(true)
    act(() => { bumpSessionEpoch() })
    expect(view.queryByRole('checkbox', { name: 'draw' })).toBeNull()
    expect(warnsBeforeLeaving()).toBe(false)
  })

  it('protects a marketplace save across navigation until its receipt updates the list', async () => {
    installFetchMock()
    const fallback = globalThis.fetch
    const api = '/api/v1/skills/marketplaces'
    const saving = waitingReply()
    const source = { provider: 'codex', path: '/home/author/tools', id: 'my-tools' }
    let calls = 0
    let published = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === api && init?.method === 'POST') {
        calls++
        return saving.request
      }
      if (String(input) === api) return jsonResponse({
        revision: published ? 'published' : 'base', discovered: [], warnings: [],
        registered: [{ ...source, plugins: published ? ['draw'] : ['removed', 'draw'] }],
      })
      if (String(input) === api + '/inspect') return jsonResponse({
        title: 'tools', warnings: [], plugins: [
          { name: 'draw', state: 'available', reason: null, packages: ['drawing'] },
        ],
      })
      return fallback(input, init)
    })
    openScreen()
    const view = within(container)
    fireEvent.click(await view.findByRole('button', { name: '마켓플레이스' }))
    fireEvent.click(await view.findByRole('button', { name: /선택\s+2$/ }))
    fireEvent.click(view.getByRole('checkbox', { name: 'removed' }))
    fireEvent.click(view.getByRole('button', { name: '선택 저장' }))
    await waitFor(() => expect(calls).toBe(1))
    render(null, { container })
    expect(warnsBeforeLeaving()).toBe(true)
    openScreen()
    const submit = await view.findByRole('button', { name: '저장 중…' })
    expect(submit.matches(':disabled')).toBe(true)
    fireEvent.click(submit)
    expect(calls).toBe(1)
    published = true
    await act(async () => saving.answer(jsonResponse({ revision: 'published', published: null, warnings: [] })))
    await view.findByRole('button', { name: '스킬 다시 적용' })
    expect((await view.findByRole<HTMLInputElement>('checkbox', { name: 'draw' })).checked).toBe(true)
    expect(view.queryByRole('button', { name: /연결 불가\s+0$/ })).not.toBeNull()
    expect(warnsBeforeLeaving()).toBe(false)
  })

  async function openFirstSkill() {
    resetShellStateForTests()
    openScreen()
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

  it('filters the list without swapping or losing an edited document', async () => {
    const reads: string[] = []
    const writes: unknown[] = []
    installFetchMock({
      onSkillRead: name => reads.push(name),
      onSkillSave: (revision, name, source) => {
        writes.push({ name, revision, source })
        return skillSave('saved_and_published', revision, 'new')
      },
    })
    const { edit, save, skillButtons } = await openFirstSkill()
    const source = '---\nname: alpha-skill\ndescription: Demo\n---\nChanged\n'
    edit(source)
    const search = within(container).getByRole('searchbox')
    fireEvent.input(search, { target: { value: 'beta-skill' } })
    await waitFor(() => expect(skillButtons()).toHaveLength(1))
    dispatchWindowKey('ArrowDown', { target: search })
    await save()
    expect(reads).toEqual(['alpha-skill'])
    expect(writes).toEqual([{ name: 'alpha-skill', revision: 'r1', source }])
  })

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
    expect(shellToasts.value.filter(toast => toast.tone === 'success')).toEqual([])
    if (status === 'saved_and_published') {
      expect(within(container).getByText('SKILL.md를 저장했습니다.').getAttribute('role')).toBe('status')
      expect(within(container).getByText('.masc/skill-history/r1.md')).toBeTruthy()
      fireEvent.input(editor(), { target: { value: 'my next edit' } })
    } else {
      expect(within(container).getByText('SKILL.md에 이미 같은 내용이 있습니다.').getAttribute('role')).toBe('status')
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

  it.each([
    ['saved_and_published', 'second'],
    ['saved_but_unpublished', 'r1'],
  ] as const)('keeps newer typing distinct from the delayed %s reply', async (status, nextRevision) => {
    const first = waitingReply()
    const inputs: Array<[string, string]> = []
    installFetchMock({
      onSkillSave: (revision, _name, source) => {
        inputs.push([revision, source])
        if (inputs.length === 1) return first.request
        return status === 'saved_and_published'
          ? skillSave('saved_and_published', revision, 'third')
          : jsonResponse({ code: 'revision_conflict', error: 'The file changed' }, 409)
      },
    })
    const { saveButton, answered, save, edit, editor } = await openFirstSkill()
    edit('first')
    fireEvent.click(saveButton())
    await waitFor(() => expect(inputs).toEqual([['r1', 'first']]))
    fireEvent.input(editor(), { target: { value: 'next draft' } })
    first.answer(skillSave(status, 'r1', 'second'))
    await answered()
    expect(editor().value).toBe('next draft')
    expect(within(container).getByText(/아직 저장하지 않았습니다/).getAttribute('role')).toBe('status')
    if (status === 'saved_but_unpublished') {
      expect(within(container).getByRole('alert').textContent).toContain('catalog unavailable')
    }
    await save()
    expect(inputs).toEqual([['r1', 'first'], [nextRevision, 'next draft']])
    expect(editor().value).toBe('next draft')
    expect(within(container).queryByText(/아직 저장하지 않았습니다/)).toBeNull()
  })

  it.each([
    ['root_unavailable', '소스 폴더의 소유자'],
    ['directory_unavailable', '보관 폴더를 만들 수 있는지'],
    ['archive_unreadable', '읽기 권한'],
    ['archive_not_private', '소유자 외에'],
    ['archive_mismatch', '두 파일을 그대로'],
    ['storage_failed', '남은 용량'],
    ['unrecognised', '이유를 서버에서 확인'],
  ])('keeps the draft and its original revision after a %s refusal', async (reason, help) => {
    const attempts: Array<[string, string]> = []
    installFetchMock({
      onSkillSave: (revision, _name, source) => {
        attempts.push([revision, source])
        return attempts.length === 1
          ? jsonResponse({ ok: false, code: 'previous_body_not_saved', reason, error: 'internal detail' }, 500)
          : skillSave('saved_and_published', revision, 'written')
      },
    })
    const { save, edit, editor } = await openFirstSkill()
    edit('my revised text')
    await save()
    const view = within(container)
    const warning = view.getByRole('alert')
    expect(warning.textContent).toContain(help)
    expect(warning.textContent).not.toContain('internal detail')
    expect(editor().value).toBe('my revised text')
    expect(attempts).toEqual([['r1', 'my revised text']])
    expect(view.queryByText('.masc/skill-history/r1.md')).toBeNull()
    await save()
    expect(attempts[1]).toEqual(['r1', 'my revised text'])
    expect(warning.isConnected).toBe(false)
    expect(view.getByText('.masc/skill-history/r1.md')).toBeTruthy()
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

  it.each([
    [403, 0, 'admin'],
    [401, 1, 'admin'],
    [403, 1, 'worker'],
  ] as const)('separates a late %i from the next visit (row %i, rechecked role %s)', async (status, index, role) => {
    const previous = waitingReply()
    const session = waitingReply()
    const recheck = vi.fn(() => session.request)
    const writes: Array<[string, string, string]> = []
    installFetchMock({
      onWhoami: recheck,
      onSkillSave: (revision, name, source) => {
        writes.push([name, revision, source])
        return writes.length === 1 ? previous.request : skillSave('saved_and_published', revision, 'published', name)
      },
    })
    const { edit, editor, saveButton, skillButtons, answered, save } = await openFirstSkill()
    edit('earlier text')
    fireEvent.click(saveButton())
    await waitFor(() => expect(writes).toEqual([['alpha-skill', 'r1', 'earlier text']]))
    fireEvent.click(skillButtons()[index]!)
    await answered()
    edit('new draft')
    await act(async () => { previous.answer(jsonResponse({ error: 'earlier save denied' }, status)) })
    await waitFor(() => expect(recheck).toHaveBeenCalledOnce())
    expect(editor().value).toBe('new draft')
    expect(within(container).queryByDisplayValue('earlier text')).toBeNull()

    const { accountId } = makeSignedInSession()
    await act(async () => { session.answer(jsonResponse({ principal: { kind: 'human', id: accountId }, role })) })
    if (role === 'worker') {
      await waitFor(() => expect(authSession.peek()).toMatchObject({ kind: 'signed_in', role }))
      expect(container.querySelector('textarea')).toBeNull()
      expect(within(container).queryByRole('button', { name: '저장' })).toBeNull()
      return
    }
    expect(editor().value).toBe('new draft')
    await save()
    const next = SKILL_FIXTURES[index]
    expect(writes[1]).toEqual([next.name, next.contentRevision, 'new draft'])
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
      preview: { reference: skillReference('alpha-skill', 'candidate') },
    }))
    await answered()
    expect(editor().value).toBe('after')
    expect(within(container).queryByText('검증 통과')).toBeNull()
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

    openScreen()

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
    openScreen()

    await waitFor(() => expect(container.querySelector('.wka-card [role="alert"]')).not.toBeNull())
    const card = container.querySelector('.wka-card [role="alert"]')!.closest('.wka-card')!
    expect(card.querySelector('.dtable-absent')).toBeNull()
  })
})
