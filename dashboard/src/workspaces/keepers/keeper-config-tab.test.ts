// @vitest-environment jsdom
import { detachment } from '../../core/keeper-disconnect.test-fixture'
import { html } from '../../lib/html'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { sayYes } from '../../test-support/confirm'
import {
  gqlScheduledAutomationPageData,
  isScheduledAutomationPageRead,
} from '../../test-support/gate-graphql'
import { openService } from '../../test-support/keeper-services'
import { openKeeperSettings, RoutedScreen } from '../../test-support/routed-screen'
import { keeperFieldCopy } from './keeper-config-copy'
import { settingsPagePath } from '../settings/settings-catalog'
import { patchbayPath } from '../../routes/paths'
import { KeeperConfigTab } from './keeper-config-tab'
import { KeeperWebhooksCard } from './keeper-webhooks-card'
import { SLACK_GUESTS_PATH, SLACK_GUEST_CODES_PATH } from './slack-guests-wire'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { navigate, resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'

const STORED = 'First rule.\nSecond rule.'
const EDITED = 'First rule.\nSecond rule.\n\n  Indented third rule.\n'

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
}

function envelope(data: unknown): Response {
  return json({ schema_version: 1, instance_id: 'i1', generated_at_unix: 1, data })
}

// Edits wait outside the tab until the session ends.
beforeEach(() => { bumpSessionEpoch() })

describe('KeeperConfigTab multi-line instructions', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-keeper-admin' })
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  // #55490: an <input type="text"> drops line breaks from its value, so a
  // Keeper's multi-line instructions saved from it became one line.
  it('keeps the line breaks of a text field in the patch it sends', async () => {
    const patchBodies: { changes?: { key?: string; value?: unknown }[] }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/api/v1/config/schema')) {
        return envelope({
          target: 'keeper:alpha',
          keeper: 'alpha',
          file_exists: true,
          file_sha256: 'sha-before',
          categories: [{
            id: 'keepers_autonomy',
            title: 'Keepers',
            field_count: 1,
            fields: [{
              table: 'keeper',
              key: 'instructions',
              full_key: 'keeper.instructions',
              type: 'text',
              current_value: STORED,
              default_value: '',
              provenance: 'keeper',
              value_state: 'written_unshipped',
              reload_scope: 'next_turn',
              secret: false,
              writable: true,
              description: '',
            }],
          }],
        })
      }
      if (url.includes('/api/v1/config/patch')) {
        patchBodies.push(JSON.parse(String(init?.body ?? '{}')))
        return envelope({
          applied: false,
          dry_run: true,
          target: 'keeper:alpha',
          changed: true,
          before_sha256: 'sha-before',
          new_sha256: 'sha-after',
          snapshot_id: null,
          reload_scope: 'next_turn',
          unified_diff: '',
          validation_warnings: [],
        })
      }
      return json({})
    }))

    const view = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="alpha" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    const editor = await waitFor(() => view.getByLabelText('개별 지시문'))
    expect(editor.tagName).toBe('TEXTAREA')
    expect((editor as HTMLTextAreaElement).value).toBe(STORED)

    fireEvent.input(editor, { target: { value: EDITED } })
    fireEvent.click(view.getByRole('button', { name: '바뀌는 것 보기' }))

    await waitFor(() => expect(patchBodies).toHaveLength(1))
    expect(patchBodies[0]!.changes).toEqual([
      { op: 'set_string', table: 'keeper', key: 'instructions', full_key: 'keeper.instructions', value: EDITED },
    ])
  })

  it('starts its settings with the instructions, even when this Keeper has none of its own', async () => {
    resetRouterForTests('/keepers/alpha/config')
    const field = (full_key: string, type: 'text' | 'string') => ({
      table: 'keeper', key: full_key.split('.').at(-1), full_key, type, current_value: '', default_value: '',
      provenance: 'default', value_state: 'inherited', reload_scope: 'next_turn', secret: false, writable: true, description: '',
    })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isScheduledAutomationPageRead(url)) return json({ data: gqlScheduledAutomationPageData([]) })
      if (!url.includes('/api/v1/config/schema')) return json({})
      // The order of the server's workspace headings.
      return envelope({
        target: 'keeper:alpha', keeper: 'alpha', file_exists: true, file_sha256: 'sha-before',
        categories: [
          { id: 'runtime_providers', title: 'Providers & Models', field_count: 1, fields: [field('keeper.max_context_override', 'string')] },
          { id: 'keepers_autonomy', title: 'Keepers & Autonomy', field_count: 2, fields: [field('keeper.group', 'string'), field('keeper.instructions', 'text')] },
        ],
      })
    }))

    const view = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="alpha" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    const editor = await view.findByRole('textbox', { name: '개별 지시문' })
    expect(view.getAllByRole('textbox')).toEqual([editor])
    expect(view.container.querySelector('[data-group]')!.contains(editor)).toBe(true)
    expect([...view.container.querySelectorAll<HTMLElement>('[data-group]')].map((group) => group.dataset.group)).toEqual(['keepers_autonomy', 'runtime_providers'])
    expect(view.queryByText('keeper.instructions')).toBeNull()
    fireEvent.click(view.getByTestId('keeper-config-show-keys'))
    expect(view.getByText('keeper.instructions')).toBeTruthy()
  })
})

/** The words on the label of a field. */
const nameOf = (field: { readonly full_key: string }) => keeperFieldCopy({ description: '', ...field }).label

interface PatchBody {
  readonly dry_run?: boolean
  readonly expected_sha256?: string
  readonly changes?: readonly { readonly full_key?: string; readonly value?: unknown }[]
}

const CONTEXT_AND_ACTIVATION_SCHEMA = {
  target: 'keeper:alpha',
  keeper: 'alpha',
  file_exists: true,
  file_sha256: 'sha-before',
  categories: [{
    id: 'keepers_runtime',
    title: 'Runtime',
    field_count: 3,
    fields: [
      {
        table: 'keeper',
        key: 'max_context_override',
        full_key: 'keeper.max_context_override',
        type: 'integer',
        range: { kind: 'integer', min_inclusive: null, max_inclusive: null },
        current_value: 400,
        default_value: null,
        provenance: 'keeper',
        value_state: 'written_unshipped',
        reload_scope: 'next_turn',
        secret: false,
        writable: true,
        description: '',
      },
      {
        table: 'keeper',
        key: 'activation_mode',
        full_key: 'keeper.activation_mode',
        type: 'enum',
        enum_values: ['autonomous', 'manual'],
        current_value: 'autonomous',
        default_value: null,
        provenance: 'keeper',
        value_state: 'written_unshipped',
        reload_scope: 'next_turn',
        secret: false,
        writable: true,
        description: '',
      },
      {
        table: 'runtime.assignments',
        key: 'runtime',
        full_key: 'runtime.assignments.runtime',
        type: 'runtime_target',
        enum_values: ['main', 'review'],
        current_value: 'main',
        default_value: null,
        provenance: 'project',
        value_state: 'written_unshipped',
        reload_scope: 'next_turn',
        secret: false,
        writable: true,
        description: '',
      },
    ],
  }],
}

// The patch reply lists every change it received as one diff line, so a diff
// on screen names exactly the changes its request carried.
function stubConfigApi(options: {
  readonly holdPatchReply?: boolean
  readonly patchStatus?: () => number | undefined
  readonly readSchema?: () => Response | Promise<Response>
} = {}) {
  const patchBodies: PatchBody[] = []
  const held: (() => void)[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (url.includes('/api/v1/config/schema')) return options.readSchema?.() ?? envelope(CONTEXT_AND_ACTIVATION_SCHEMA)
    if (url.includes('/api/v1/config/patch')) {
      const body = JSON.parse(String(init?.body ?? '{}')) as PatchBody
      patchBodies.push(body)
      if (options.holdPatchReply) await new Promise<void>((release) => { held.push(release) })
      const refusal = options.patchStatus?.()
      if (refusal !== undefined) return json({ error: { message: 'rejected preview' } }, refusal)
      const applied = body.dry_run === false
      return envelope({
        applied,
        dry_run: !applied,
        target: 'keeper:alpha',
        changed: true,
        before_sha256: 'sha-before',
        new_sha256: 'sha-after',
        snapshot_id: applied ? 'snap-1' : null,
        reload_scope: 'next_turn',
        unified_diff: (body.changes ?? []).map((c) => `+${c.full_key} = ${String(c.value)}`).join('\n'),
        validation_warnings: [],
      })
    }
    return json({})
  }))
  return { patchBodies, releasePatchReplies: () => held.splice(0).forEach((release) => release()) }
}

function renderAlpha() {
  const view = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="alpha" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
  return {
    view,
    diff: () => view.container.querySelector('[data-testid="settings-unified-diff"]')?.textContent ?? null,
    contextInput: () => waitFor(() => view.getByLabelText('컨텍스트 크기 (토큰)')),
    pickActivation: (value: string) =>
      fireEvent.change(view.getByLabelText('언제 일하나'), { target: { value } }),
    preview: () => fireEvent.click(view.getByRole('button', { name: '바뀌는 것 보기' })),
    apply: () => fireEvent.click(view.getByRole('button', { name: '저장' })),
  }
}

function category(id: string, fields: readonly unknown[]) {
  return { id, title: id, field_count: fields.length, fields }
}

// The server sends a number's bounds with it, open ones as null.
const OPEN_RANGES: Readonly<Record<string, unknown>> = {
  integer: { kind: 'integer', min_inclusive: null, max_inclusive: null },
  float: { kind: 'float', min_inclusive: null, min_exclusive: null, max_inclusive: null, max_exclusive: null },
}

function keeperField(key: string, type: string, value: unknown, table = 'keeper') {
  return {
    table, key, full_key: `${table}.${key}`, type, current_value: value,
    ...(type in OPEN_RANGES ? { range: OPEN_RANGES[type] } : {}),
    default_value: null, provenance: 'keeper', value_state: 'written_unshipped', reload_scope: 'next_turn', secret: false, writable: true,
  }
}

describe('Keeper connections', () => {
  beforeEach(() => {
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetRouterForTests('/keepers/alpha/config?section=services')
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-keeper-admin' })
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
    vi.useRealTimers()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
    resetRouterForTests()
  })

  const github = { provider: 'github', provider_label: 'GitHub', attached: true, enabled: true }
  const refreshed = (account: string) => ({
    keeper: 'alpha', provider: 'slack', provider_label: 'Slack', account, discovered_at: 1, tools: ['a'],
  })
  const slack = { provider: 'slack', provider_label: 'Slack', attached: false, several_accounts: true }
  function setup(request: (url: string, init?: RequestInit) => Response | Promise<Response>) {
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/config/schema')) return envelope(CONTEXT_AND_ACTIVATION_SCHEMA)
      if (isScheduledAutomationPageRead(url)) return json({ data: gqlScheduledAutomationPageData([]) })
      if (url.endsWith('/webhooks')) return json({ keeper: 'alpha', complete: true, connections: [] })
      if (url.includes('/graphql')) return json({ data: { gateConnectors: [] } })
      return request(url, init)
    })
    return renderAlpha().view
  }

  it('links to the Slack request patch of an operator Keeper without issuing an invitation', async () => {
    resetRouterForTests('/keepers/alpha/config?section=connections')
    const requests: string[] = []
    const view = setup((url, init) => {
      if (url.startsWith(SLACK_GUESTS_PATH) || url.startsWith(SLACK_GUEST_CODES_PATH)) {
        requests.push(init?.method ?? 'GET')
        return json({
          owner: { state: 'active', team_id: 'T0TEAM', slack_user_id: 'U0OWNER' },
          grants: [], invitations: [],
          guest_path: { state: 'open', patch_id: 'partner-requests', mention_list: { channels: [{ id: 'C0CHAT' }], members: ['U0PARTNER'] }, asks: [], reviewed: true },
        })
      }
      if (url.endsWith('/composite')) return json({ secret_projection: { error: null, saved_env: [] } })
      return json({ keeper: 'alpha', providers: [slack] })
    })
    const panel = within(await view.findByTestId('slack-guest-mentions'))
    const link = panel.getByRole('link', { name: /Patchbay 열기/ })
    expect(link.getAttribute('href')).toBe(`#${patchbayPath('partner-requests')}`)
    expect(requests).toEqual(['GET'])
  })

  it('retries each stalled Config read independently without replacing a draft or moving focus outside the card', async () => {
    resetRouterForTests('/keepers/alpha/config')
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    const hits: string[] = []
    const writes: string[] = []
    const stalled = new Set<string>()
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const urlStr = String(input)
      const path = new URL(urlStr, 'http://localhost').pathname
      if (init?.method !== 'GET') writes.push(path)
      const source = isScheduledAutomationPageRead(urlStr) ? 'scheduled-automation' : path.split('/').at(-1)!
      if (!['schema', 'scheduled-automation', 'attached-tools'].includes(source)) return json({})
      hits.push(source)
      if (!stalled.has(source)) {
        stalled.add(source)
        return new Response(new ReadableStream({
          start(controller) {
            init!.signal!.addEventListener('abort', () => controller.error(new DOMException('Aborted', 'AbortError')))
          },
        }), { headers: { 'content-type': 'application/json' } })
      }
      if (source === 'schema') return envelope(CONTEXT_AND_ACTIVATION_SCHEMA)
      if (source === 'attached-tools') return json({ keeper: 'alpha', providers: [github] })
      return json({ data: gqlScheduledAutomationPageData([]) })
    })
    const { view } = renderAlpha()
    await act(async () => { await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS) })
    for (const name of ['지시문 · 동작', '이 Keeper의 예약']) {
      const card = within(view.getByRole('region', { name }))
      expect(card.getByRole('alert').textContent).toContain('응답 시간')
    }
    const retry = async (button: HTMLElement) => {
      button.focus()
      fireEvent.click(button)
      await act(async () => { await vi.advanceTimersByTimeAsync(0) })
    }
    await retry(view.getByRole('button', { name: '설정 새로고침' }))
    const editor = view.getByLabelText('컨텍스트 크기 (토큰)') as HTMLInputElement
    fireEvent.input(editor, { target: { value: '8192' } })
    await retry(within(view.getByRole('region', { name: '이 Keeper의 예약' })).getByRole('button', { name: '다시 읽기' }))
    expect(hits.slice(2)).toEqual(['schema', 'scheduled-automation'])
    expect(view.getByLabelText('컨텍스트 크기 (토큰)')).toBe(editor)
    expect(editor.value).toBe('8192')

    openKeeperSettings('alpha', 'services')
    await act(async () => { await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS) })
    expect(within(view.getByRole('region', { name: '서비스 로그인' })).getByRole('alert').textContent).toContain('응답 시간')
    await retry(view.getByRole('button', { name: '연결 다시 불러오기' }))
    expect(document.activeElement).toBe(view.getByRole('heading', { name: '서비스 로그인' }))
    expect(view.queryByRole('button', { name: '연결 다시 불러오기' })).toBeNull()

    openKeeperSettings('alpha')
    expect((view.getByLabelText('컨텍스트 크기 (토큰)') as HTMLInputElement).value).toBe('8192')
    expect(writes).toEqual([])
  })

  it('saves a secret with Enter in one of its fields, once for one press', async () => {
    resetRouterForTests('/keepers/alpha/config?section=secrets')
    const writes: unknown[] = []
    const view = setup((url, init) => {
      if (url.endsWith('/secrets')) writes.push(JSON.parse(String(init?.body)))
      return json({ ok: true, secret_projection: { error: null, saved_env: [] } })
    })
    fireEvent.input(view.getByLabelText('시크릿 이름'), { target: { value: 'EXAMPLE_KEY' } })
    const value = view.getByLabelText('시크릿 값')
    fireEvent.input(value, { target: { value: 'fixture' } })
    // An Enter that ends a composition belongs to the input method.
    fireEvent.keyDown(value, { key: 'Enter', isComposing: true })
    fireEvent.keyDown(value, { key: 'Enter', repeat: true })
    expect(writes).toEqual([])
    fireEvent.keyDown(value, { key: 'Enter' })
    await waitFor(() => expect(writes).toHaveLength(1))
    expect(writes[0]).toMatchObject({ name: 'EXAMPLE_KEY', value: 'fixture' })
  })

  it('locks secret edits and duplicate actions while saving, keeping the draft after rejection', async () => {
    resetRouterForTests('/keepers/alpha/config?section=secrets')
    const writes: string[] = []
    let answer!: (response: Response) => void
    const reply = new Promise<Response>(resolve => { answer = resolve })
    const view = setup(url => {
      if (!url.endsWith('/secrets')) return json({ keeper: 'alpha', providers: [] })
      writes.push(url)
      return reply
    })
    const name = view.getByLabelText('시크릿 이름') as HTMLInputElement
    const value = view.getByLabelText('시크릿 값') as HTMLInputElement
    fireEvent.input(name, { target: { value: 'EXAMPLE_KEY' } })
    fireEvent.input(value, { target: { value: 'draft' } })
    const save = view.getByRole('button', { name: '시크릿 저장' })
    save.focus()
    fireEvent.click(save)
    expect(name.readOnly && value.readOnly).toBe(true)
    expect(view.getByLabelText('시크릿 범위').matches(':disabled')).toBe(true)
    fireEvent.click(save)
    await waitFor(() => expect(writes).toHaveLength(1))
    answer(json({ error: { message: 'blocked' } }, 400))
    await waitFor(() => expect(value.readOnly).toBe(false))
    expect(writes).toHaveLength(1)
    expect(value.value).toBe('draft')
    expect(document.activeElement).toBe(save)
  })

  it('says that a secret was not saved after the person went to another tab', async () => {
    resetRouterForTests('/keepers/alpha/config?section=secrets')
    let answer!: (response: Response) => void
    const reply = new Promise<Response>(resolve => { answer = resolve })
    const view = setup(url => url.endsWith('/secrets') ? reply : json({ keeper: 'alpha', providers: [] }))
    fireEvent.input(view.getByLabelText('시크릿 이름'), { target: { value: 'EXAMPLE_KEY' } })
    fireEvent.input(view.getByLabelText('시크릿 값'), { target: { value: 'fixture' } })
    fireEvent.click(view.getByRole('button', { name: '시크릿 저장' }))
    openKeeperSettings('alpha', 'services')
    expect(view.queryByLabelText('시크릿 이름')).toBeNull()
    await act(async () => { answer(json({ error: { message: 'blocked' } }, 400)) })
    await waitFor(() => expect(shellToasts.value.map(({ tone }) => tone)).toEqual(['error']))
    const told = shellToasts.value[0]!.message
    for (const known of ['alpha', 'EXAMPLE_KEY', 'blocked']) expect(told).toContain(known)
    expect(told).not.toContain('fixture')
  })

  it('waits for a secret that is being saved when the person comes back, and then lists it', async () => {
    resetRouterForTests('/keepers/alpha/config?section=secrets')
    let answer!: (response: Response) => void
    const reply = new Promise<Response>(resolve => { answer = resolve })
    const saved = { secret_projection: { error: null, saved_env: [{ scope: 'keeper', name: 'EXAMPLE_KEY', source: 'file' }] } }
    let isKept = false
    const writes: string[] = []
    const view = setup(url => {
      if (url.endsWith('/composite')) return json(isKept ? saved : { secret_projection: { error: null, saved_env: [] } })
      if (!url.endsWith('/secrets')) return json({ keeper: 'alpha', providers: [] })
      writes.push(url)
      return reply
    })
    const save = () => view.getByRole('button', { name: /^(시크릿 저장|저장 중…)$/ })
    const type = (label: string, value: string) => fireEvent.input(view.getByLabelText(label), { target: { value } })
    type('시크릿 이름', 'EXAMPLE_KEY')
    type('시크릿 값', 'fixture')
    fireEvent.click(save())
    openKeeperSettings('alpha', 'services')
    openKeeperSettings('alpha', 'secrets')
    expect((view.getByLabelText('시크릿 값') as HTMLInputElement).readOnly).toBe(true)
    fireEvent.click(save())
    await act(async () => {
      isKept = true
      answer(json({ ok: true, ...saved }))
    })
    expect((await view.findByRole('list', { name: '저장된 시크릿' })).textContent).toContain('EXAMPLE_KEY')
    expect((view.getByLabelText('시크릿 값') as HTMLInputElement).readOnly).toBe(false)
    expect(writes).toHaveLength(1)
  })

  it('does not let an in-flight secret write from a previous session epoch lock or delay the new epoch', async () => {
    resetShellStateForTests()
    resetRouterForTests('/keepers/alpha/config?section=secrets')
    let resolveEpoch1Write!: (response: Response) => void
    let resolveEpoch2Write!: (response: Response) => void
    let writeCount = 0
    let compositeReads = 0
    const epoch2Secrets = {
      secret_projection: {
        error: null,
        saved_env: [{ scope: 'keeper', name: 'WORKSPACE_TWO_KEY', source: 'file' }],
      },
    }
    const view = setup((url) => {
      if (url.endsWith('/composite')) {
        compositeReads += 1
        return json(compositeReads === 1 ? { secret_projection: { error: null, saved_env: [] } } : epoch2Secrets)
      }
      if (!url.endsWith('/secrets')) return json({ keeper: 'alpha', providers: [] })
      writeCount += 1
      return new Promise<Response>((resolve) => {
        if (writeCount === 1) resolveEpoch1Write = resolve
        else resolveEpoch2Write = resolve
      })
    })
    const saveBtn = () => view.getByRole('button', { name: /^(시크릿 저장|저장 중…)$/ })
    fireEvent.input(view.getByLabelText('시크릿 이름'), { target: { value: 'OLD_KEY' } })
    fireEvent.input(view.getByLabelText('시크릿 값'), { target: { value: 'old-secret' } })
    fireEvent.click(saveBtn())
    expect(writeCount).toBe(1)

    // Leave tab, switch session epoch (workspace change), and reopen secrets for the same Keeper name.
    openKeeperSettings('alpha', 'services')
    act(() => {
      bumpSessionEpoch()
    })
    openKeeperSettings('alpha', 'secrets')

    // New epoch card is immediately unlocked and reads its own secrets without waiting for epoch 1's write.
    expect((view.getByLabelText('시크릿 값') as HTMLInputElement).readOnly).toBe(false)
    expect((await view.findByRole('list', { name: '저장된 시크릿' })).textContent).toContain('WORKSPACE_TWO_KEY')

    // Start a write in epoch 2; late settlement of epoch 1's write must not unlock epoch 2 or toast an error.
    fireEvent.input(view.getByLabelText('시크릿 이름'), { target: { value: 'NEW_KEY' } })
    fireEvent.input(view.getByLabelText('시크릿 값'), { target: { value: 'new-secret' } })
    fireEvent.click(saveBtn())
    expect(writeCount).toBe(2)
    expect((view.getByLabelText('시크릿 값') as HTMLInputElement).readOnly).toBe(true)

    await act(async () => {
      resolveEpoch1Write(json({ error: { message: 'stale workspace failure' } }, 500))
    })
    expect((view.getByLabelText('시크릿 값') as HTMLInputElement).readOnly).toBe(true)
    expect(shellToasts.value).toEqual([])

    await act(async () => {
      resolveEpoch2Write(json({
        ok: true,
        secret_projection: {
          error: null,
          saved_env: [
            { scope: 'keeper', name: 'WORKSPACE_TWO_KEY', source: 'file' },
            { scope: 'keeper', name: 'NEW_KEY', source: 'file' },
          ],
        },
      }))
    })
    await waitFor(() => expect((view.getByLabelText('시크릿 값') as HTMLInputElement).readOnly).toBe(false))
    expect(view.getByRole('list', { name: '저장된 시크릿' }).textContent).toContain('NEW_KEY')
  })

  it('deletes a saved secret from its own row, and still can while the server refuses to give the Keeper its secrets', async () => {
    resetRouterForTests('/keepers/alpha/config?section=secrets')
    const row = (scope: string, name: string, source = 'file') => ({ scope, name, source })
    const reference = row('shared', 'TOKEN', 'reference')
    const own = row('keeper', 'TOKEN')
    const answer = (error: string | null, saved_env: readonly unknown[]) => ({ secret_projection: { error, saved_env } })
    const writes: unknown[] = []
    const view = setup((url, init) => {
      if (url.endsWith('/composite')) return json(answer('TOKEN is both a file and a reference', [row('shared', 'TOKEN'), reference, own]))
      if (!url.endsWith('/secrets')) return json({ keeper: 'alpha', providers: [] })
      writes.push(JSON.parse(String(init?.body)))
      // The delete worked. Another value the server cannot read does not turn it into a failure.
      return json({ ok: true, ...answer('another value is not read', [reference, own]) })
    })
    const list = await view.findByRole('list', { name: '저장된 시크릿' })
    const rows = within(list)
    expect(view.getByText(/TOKEN is both a file and a reference/).getAttribute('role')).toBe('alert')
    // The reference has no delete: only refs.toml takes it away.
    expect(rows.getAllByRole('listitem')).toHaveLength(3)
    expect(rows.getAllByRole('button')).toHaveLength(2)

    fireEvent.click(rows.getByRole('button', { name: 'TOKEN 삭제 (모든 Keeper)' }))
    expect(writes).toEqual([])
    await sayYes(list, '삭제')
    await waitFor(() => expect(rows.getAllByRole('listitem')).toHaveLength(2))
    expect(writes).toEqual([{ action: 'delete_env', scope: 'shared', name: 'TOKEN' }])
    expect(rows.getByRole('button', { name: 'TOKEN 삭제 (이 Keeper만)' })).toBeTruthy()
  })

  it('offers no secret form for a Keeper the server has no record of', async () => {
    resetRouterForTests('/keepers/alpha/config?section=secrets')
    const view = setup(url => url.endsWith('/composite')
      ? json({ error: 'keeper "sangsu" not found' }, 404)
      : json({ keeper: 'alpha', providers: [github] }))
    expect(await view.findByTestId('keeper-secrets-never-ran')).toBeTruthy()
    expect(view.queryByRole('button', { name: '시크릿 저장' })).toBeNull()
  })

  it.each([undefined, null, 'false'])('does not guess a switch direction when enabled is %s', async enabled => {
    const view = setup(() => json({ keeper: 'alpha', providers: [{ ...github, enabled }] }))
    await view.findAllByText(/서비스가 켜져 있는지 확인할 수 없습니다/)
    expect(view.queryByRole('switch', { name: 'GitHub 사용' })).toBeNull()
  })

  it('keeps a refused switch on screen while the services are read again and another one is opened', async () => {
    let reads = 0
    const view = setup(url => {
      if (url.includes('/attached-tools')) {
        reads++
        return json({ keeper: 'alpha', providers: [github, { ...slack, problem: reads === 1 ? 'expired' : 'needs auth' }] })
      }
      // The Slack guests card reads its own list; only the switch is refused.
      if (url.includes('/slack-guests')) return json({ grants: [], invitations: [], owner: { state: 'unregistered' } })
      if (url.endsWith('/composite')) return json({ secret_projection: { error: null, saved_env: [] } })
      return json({ error: { message: 'switch refused' } }, 400)
    })
    // The one that needs a person is opened first.
    expect(await view.findByText(/expired/)).toBeTruthy()
    await openService(view.container, 'GitHub')
    fireEvent.click(view.getByRole('switch', { name: 'GitHub 사용' }))
    const refused = () => view.getByText(/switch refused/).closest('[role=alert]')
    await waitFor(() => expect(refused()?.textContent).toContain('GitHub'))
    await openService(view.container, 'Slack')
    expect(await view.findByText(/needs auth/)).toBeTruthy()
    expect(refused()).not.toBeNull()
    // A narrow window hides the service while its list is read, and must not hide the failure with it.
    expect(view.getByRole('region', { name: '서비스 설정' }).contains(refused()!)).toBe(false)
  })

  it.each([
    ['missing providers', { keeper: 'alpha' }],
    ['wrong Keeper', { keeper: 'beta', providers: [] }],
  ])('keeps the observed connections when switch recovery returns %s', async (_case, invalid) => {
    let reads = 0
    let switches = 0
    const view = setup(url => {
      if (url.includes('/attached-tools')) {
        reads++
        if (reads === 1) return json({ keeper: 'alpha', providers: [github] })
        if (reads === 2) return json(invalid)
        return json({ keeper: 'alpha', providers: [] })
      }
      if (url.endsWith('/identity-switch')) {
        switches++
        return json({ ok: true, keeper: 'beta', provider: 'github', enabled: false })
      }
      return json({})
    })

    const toggle = await view.findByRole('switch', { name: 'GitHub 사용' })
    fireEvent.click(toggle)
    await view.findByText(/마지막 연결 목록 · 갱신 실패/)
    expect(view.getByRole('switch', { name: 'GitHub 사용' }).getAttribute('aria-checked')).toBe('true')
    expect(switches).toBe(1)

    fireEvent.click(view.getByRole('button', { name: '연결 다시 불러오기' }))
    await waitFor(() => {
      expect(view.queryByText(/마지막 연결 목록 · 갱신 실패/)).toBeNull()
      expect(view.queryByRole('switch', { name: 'GitHub 사용' })).toBeNull()
    })
    expect(reads).toBe(3)
    expect(switches).toBe(1)
  })

  it.each([true, false])('recovers removed focus after disconnect only if it did not move (stay %s)', async stay => {
    let answer!: (response: Response) => void
    const reply = new Promise<Response>(resolve => { answer = resolve })
    let reads = 0
    const view = setup(url => {
      if (url.includes('/attached-tools')) return ++reads === 1 ? json({ keeper: 'alpha', providers: [github] }) : reply
      return json({ ok: true })
    })
    const disconnect = await view.findByRole('button', { name: 'GitHub 연결 해제' })
    disconnect.focus()
    fireEvent.click(disconnect)
    await waitFor(() => expect(reads).toBe(2))
    const other = view.getByRole('link', { name: '도구 호출 기록' })
    if (!stay) other.focus()
    answer(json({ keeper: 'alpha', providers: [{ ...github, attached: false }] }))
    await waitFor(() => expect(disconnect.isConnected).toBe(false))
    // The detail stays with the service, which can now be connected again.
    expect(view.getByRole('button', { name: 'GitHub 연결' })).toBeTruthy()
    expect(document.activeElement).toBe(stay ? view.getByRole('region', { name: '서비스 설정' }) : other)
  })

  // The attached-tools reply as the server gives it, and every write with its body.
  function setupAccounts(
    reply: () => unknown,
    refused?: (path: string) => boolean,
    revocation?: unknown,
    shareReply?: Promise<Response>,
  ) {
    const writes: Array<{ path: string, body: unknown }> = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/config/schema')) return envelope(CONTEXT_AND_ACTIVATION_SCHEMA)
      if (isScheduledAutomationPageRead(url)) return json({ data: gqlScheduledAutomationPageData([]) })
      if (url.endsWith('/webhooks')) return json({ keeper: 'alpha', complete: true, connections: [] })
      if (url.includes('/graphql')) {
        return json({ data: {
          gateConnectors: [],
          keeperGroups: { __typename: 'KeeperGroupsSnapshot', groups: [], configuredKeeperNames: ['alpha', 'beta'] },
        } })
      }
      if (url.endsWith('/composite')) return json({ secret_projection: { error: null, saved_env: [] } })
      if (url.includes('/attached-tools')) return json({ keeper: 'alpha', providers: reply() })
      if (url.includes('/share-choices')) return json({ keepers: [{ keeper: 'alpha', login: 'none' }, { keeper: 'beta', login: 'its_own' }] })
      const path = new URL(url, 'http://localhost').pathname
      if (init?.method === 'POST') writes.push({ path, body: JSON.parse(String(init.body)) })
      if (shareReply !== undefined && path.endsWith('/oauth/share')) return shareReply
      if (refused?.(path) === true) return json({ error: { message: 'token revoked' } }, 400)
      if (path.endsWith('/oauth-login')) {
        return json({ authorize_url: 'https://example.invalid/authorize', attempt_id: 'attempt-1', expires_in: 60 })
      }
      if (path.endsWith('/identity-refresh')) {
        const { account = 'default' } = JSON.parse(String(init?.body))
        return json(refreshed(account))
      }
      if (path.endsWith('/oauth/disconnect')) {
        const { keeper, provider, account, revoke } = JSON.parse(String(init?.body))
        const receipt = detachment(keeper, provider, account)
        return json(revoke ? { ...receipt, revocation } : receipt)
      }
      return json({ ok: true })
    })
    return { view: renderAlpha().view, writes }
  }

  it('shows each account of a service and detaches one by its name', async () => {
    const accounts = [
      { account: 'default', tool_count: 3, discovered_at: 1 },
      { account: 'home', problem: 'catalog unreadable' },
      { account: 'work', tool_count: 2, discovered_at: 1 },
    ]
    const { view, writes } = setupAccounts(() => [{ ...slack, attached: true, enabled: true, tools: ['a', 'b', 'c'], accounts }])
    const chips = within(await view.findByRole('list', { name: 'Slack 계정' }))
    const items = chips.getAllByRole('listitem')
    expect(items.map(item => item.querySelector('.kp-identity-account-name')?.textContent)).toEqual(['default', 'home', 'work'])
    expect(items.map(item => item.querySelector('.kp-identity-account-note')?.textContent?.trim())).toEqual([
      '· 도구 3개',
      '· ⚠ catalog unreadable',
      '· 도구 2개',
    ])
    expect(items.map(item => within(item).getAllByRole('button').map(button => button.textContent?.trim()))).toEqual([
      ['갱신', '해제'],
      ['갱신', '해제'],
      ['갱신', '해제'],
    ])
    // `home` does not read, and the row says so beside the count.
    expect(view.getByText('연결됨 · 계정 3개 · ⚠ 계정 확인 필요')).toBeTruthy()
    // The row's own detach would reach default alone, so with several accounts each chip has its own.
    expect(view.queryByRole('button', { name: 'Slack 연결 해제' })).toBeNull()
    const detachWork = view.getByRole('button', { name: 'Slack work 계정 연결 해제' })
    detachWork.focus()
    fireEvent.click(detachWork)
    // While it runs every chip waits, and the pressed one keeps the focus.
    const detachDefault = view.getByRole('button', { name: 'Slack default 계정 연결 해제' })
    expect(detachDefault.getAttribute('aria-disabled')).toBe('true')
    fireEvent.click(detachDefault)
    expect(document.activeElement).toBe(detachWork)
    await waitFor(() => expect(view.getByRole('button', { name: 'Slack default 계정 연결 해제' }).getAttribute('aria-disabled')).toBe('false'))
    fireEvent.click(view.getByRole('button', { name: 'Slack default 계정 연결 해제' }))
    await waitFor(() => expect(writes).toHaveLength(2))
    expect(writes).toEqual([
      { path: '/api/v1/keepers/oauth/disconnect', body: { keeper: 'alpha', provider: 'slack', account: 'work' } },
      { path: '/api/v1/keepers/oauth/disconnect', body: { keeper: 'alpha', provider: 'slack' } },
    ])
  })

  it('says which login ended and logs that account in again', async () => {
    const open = vi.spyOn(window, 'open').mockReturnValue(null)
    const accounts = [
      { account: 'default', tool_count: 1, discovered_at: 1 },
      { account: 'work', tool_count: 2, discovered_at: 1, login_ended_at: 1_798_110_180 },
    ]
    const { view, writes } = setupAccounts(() => [{ ...slack, attached: true, enabled: true, tools: ['a'], accounts }])
    const chips = within(await view.findByRole('list', { name: 'Slack 계정' }))
    const [first, ended] = chips.getAllByRole('listitem')
    expect(first!.textContent).not.toContain('다시 로그인')
    expect(ended!.textContent).toContain('다시 로그인 필요')
    expect(view.getByText(/연결됨 · 계정 2개 · ⚠ 다시 로그인 필요/)).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: 'Slack work 계정 다시 로그인' }))
    await waitFor(() => expect(writes.map(write => write.path)).toContain('/api/v1/keepers/alpha/oauth-login'))
    expect(writes.find(write => write.path.endsWith('/oauth-login'))!.body).toMatchObject({ provider: 'slack', account: 'work' })
    open.mockRestore()
  })

  it('offers the login again on a service with one account when its login ended', async () => {
    const accounts = [{ account: 'default', tool_count: 1, discovered_at: 1, login_ended_at: 1_798_110_180 }]
    const { view } = setupAccounts(() => [{ ...slack, attached: true, enabled: true, tools: ['a'], accounts }])
    expect(await view.findByRole('button', { name: 'Slack 다시 로그인' })).toBeTruthy()
    expect(view.getByText('연결됨 · 도구 1개 · ⚠ 다시 로그인 필요')).toBeTruthy()
  })

  it('asks the service to revoke only when that is chosen, and says then what it may cut off', async () => {
    const row = { ...slack, attached: true, enabled: true, tools: ['a'], accounts: [{ account: 'default', tool_count: 1, discovered_at: 1 }] }
    const { view, writes } = setupAccounts(() => [{ ...row, login_kept_here: true }])
    const choice = await view.findByRole('checkbox', { name: 'Slack 해제할 때 서비스에도 폐기 요청' })
    expect(view.queryByText('같은 앱으로 로그인한 다른 Keeper도 끊길 수 있습니다.')).toBeNull()
    const hint = document.getElementById(choice.getAttribute('aria-describedby')!)
    expect(hint?.textContent).toContain('고르지 않으면 서비스에는 로그인이 남습니다.')
    fireEvent.click(view.getByRole('button', { name: 'Slack 연결 해제' }))
    await waitFor(() => expect(writes).toHaveLength(1))
    fireEvent.click(choice)
    expect(view.getByText('같은 앱으로 로그인한 다른 Keeper도 끊길 수 있습니다.')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: 'Slack 연결 해제' }))
    await waitFor(() => expect(writes).toHaveLength(2))
    expect(writes.map(write => write.body)).toEqual([
      { keeper: 'alpha', provider: 'slack' },
      { keeper: 'alpha', provider: 'slack', revoke: true },
    ])
  })

  it.each([
    ['receipt_status', '해제 기록 저장'],
    ['registration_reset', '서비스 등록 정보 초기화'],
  ])('reports a completed local detach with an unconfirmed %s without repeating it', async (key, notice) => {
    const request = vi.fn(() => json({ ...detachment('alpha', 'github'), [key]: 'unconfirmed' }))
    const view = setup(url => url.endsWith('/oauth/disconnect')
      ? request()
      : json({ keeper: 'alpha', providers: [{ ...github, tools: ['issues'] }] }))
    fireEvent.click(await view.findByRole('button', { name: 'GitHub 연결 해제' }))
    const alert = await view.findByText(text => text.includes('연결은 해제했습니다') && text.includes(notice))
    expect(alert.closest('[role=alert]')).not.toBeNull()
    expect(request).toHaveBeenCalledTimes(1)
  })

  it.each([
    [{ kind: 'failed', detail: 'HTTP 503' }, 'HTTP 503'],
    [{ kind: 'not_sent', detail: 'no client on record' }, 'no client on record'],
    [{ kind: 'not_published' }, '서비스가 폐기 요청을 받지 않거나, 보낼 토큰이 없었음'],
    [undefined, '서버 답에 폐기 결과가 없음'],
  ])('says that the service still takes the login when it answers %j', async (revocation, why) => {
    const row = { ...slack, attached: true, enabled: true, tools: ['a'], accounts: [{ account: 'default', tool_count: 1, discovered_at: 1 }] }
    const { view } = setupAccounts(() => [{ ...row, login_kept_here: true }], undefined, revocation)
    fireEvent.click(await view.findByRole('checkbox', { name: 'Slack 해제할 때 서비스에도 폐기 요청' }))
    fireEvent.click(view.getByRole('button', { name: 'Slack 연결 해제' }))
    const alert = (await view.findByText(/서비스에서 폐기되지 않았습니다/)).closest('[role=alert]')
    expect(alert?.textContent).toContain(`서비스의 계정 설정에서 끊으세요. (${why})`)
  })

  it('raises no alarm when the service revoked the login, or was not asked to', async () => {
    const row = { ...slack, attached: true, enabled: true, tools: ['a'], accounts: [{ account: 'default', tool_count: 1, discovered_at: 1 }] }
    const { view, writes } = setupAccounts(() => [{ ...row, login_kept_here: true }], undefined, { kind: 'revoked' })
    const choice = await view.findByRole('checkbox', { name: 'Slack 해제할 때 서비스에도 폐기 요청' })
    fireEvent.click(view.getByRole('button', { name: 'Slack 연결 해제' }))
    await waitFor(() => expect(writes).toHaveLength(1))
    fireEvent.click(choice)
    fireEvent.click(view.getByRole('button', { name: 'Slack 연결 해제' }))
    await waitFor(() => expect(shellToasts.value.some(toast => toast.message.includes('폐기함'))).toBe(true))
    expect(view.queryByText(/폐기되지 않았습니다/)).toBeNull()
  })

  it('gives the login of this Keeper to another one, and then says who uses it', async () => {
    const accounts = [{ account: 'default', tool_count: 1, discovered_at: 1 }]
    let users: readonly string[] = []
    const { view, writes } = setupAccounts(() => [{
      ...slack, attached: true, enabled: true, tools: ['a'], accounts, login_kept_here: true, several_accounts: true,
      shared_logins: users.length === 0 ? [] : [{ account: 'default', keepers: users }],
    }])
    fireEvent.click(await view.findByRole('button', { name: 'Slack 로그인 같이 쓰기' }))
    fireEvent.click(await view.findByRole('checkbox', { name: /beta/ }))
    users = ['alpha', 'beta']
    fireEvent.click(view.getByRole('button', { name: '같이 쓰기' }))
    expect(await view.findByText('Keeper 2명')).toBeTruthy()
    expect(writes).toEqual([
      { path: '/api/v1/keepers/oauth/share', body: { provider: 'slack', keeper: 'alpha', keepers: ['beta'] } },
    ])
    // Shared already, so the row offers to add Keepers to it and not to share it again.
    expect(view.queryByRole('button', { name: 'Slack 로그인 같이 쓰기' })).toBeNull()
  })

  it('keeps a shared login request and reports its failure after switching services', async () => {
    let resolveShare!: (response: Response) => void
    const reply = new Promise<Response>(resolve => { resolveShare = resolve })
    let reads = 0
    const { view, writes } = setupAccounts(() => {
      reads++
      return [
        { ...slack, attached: true, shared_logins: [{ account: 'default', keepers: ['beta'] }] },
        { ...slack, provider: 'notion', provider_label: 'Notion', attached: true },
      ]
    }, undefined, undefined, reply)
    const useLogin = () => view.getByRole('button', { name: 'Slack 로그인을 이 Keeper도 쓰기' })
    await openService(view.container, 'Slack')
    fireEvent.click(useLogin())
    await waitFor(() => expect(writes).toHaveLength(1))

    await openService(view.container, 'Notion')
    await openService(view.container, 'Slack')
    expect(useLogin().getAttribute('aria-disabled')).toBe('true')
    fireEvent.click(useLogin())
    expect(writes).toHaveLength(1)

    await openService(view.container, 'Notion')
    await act(async () => { resolveShare(json({ error: { message: 'token revoked' } }, 400)) })
    expect(await view.findByText('Slack: token revoked')).toBeTruthy()
    // What the server kept of the request is read, whichever service is shown.
    await waitFor(() => expect(reads).toBe(2))
  })

  it('keeps the account being named while another service is looked at', async () => {
    const { view } = setupAccounts(() => ['slack', 'notion'].map(provider => ({
      ...slack, provider, provider_label: provider, attached: true, several_accounts: true, login_kept_here: true,
      registration_client_names: ['MASC'],
      accounts: [{ account: 'default', tool_count: 1, discovered_at: 1 }],
    })))
    const name = () => view.getByLabelText('계정 이름') as HTMLInputElement
    await openService(view.container, 'slack')
    fireEvent.click(view.getByRole('button', { name: 'slack 계정 추가' }))
    fireEvent.input(name(), { target: { value: 'work' } })
    const registration = () => view.getByRole('combobox', { name: /등록 이름/ }) as HTMLSelectElement
    fireEvent.change(registration(), { target: { value: 'MASC' } })
    await openService(view.container, 'notion')
    fireEvent.click(view.getByRole('button', { name: 'notion 계정 추가' }))
    expect(name().value).toBe('')
    await openService(view.container, 'slack')
    expect([name().value, registration().value]).toEqual(['work', 'MASC'])
    // The person picked a service and not its field.
    expect(document.activeElement).not.toBe(name())
    // Closing the form is what throws the name away.
    fireEvent.click(view.getByRole('button', { name: 'slack 계정 추가' }))
    fireEvent.click(view.getByRole('button', { name: 'slack 계정 추가' }))
    expect(name().value).toBe('')
    // Its button was drawn anew when the service was shown again, and still has the focus back.
    await openService(view.container, 'notion')
    await openService(view.container, 'slack')
    fireEvent.click(view.getByRole('button', { name: '취소' }))
    expect(document.activeElement).toBe(view.getByRole('button', { name: 'slack 계정 추가' }))
  })

  it('never asks the service to revoke a login that other Keepers use', async () => {
    const accounts = [
      { account: 'default', tool_count: 1, discovered_at: 1, shared: true },
      { account: 'work', tool_count: 1, discovered_at: 1, shared: false },
    ]
    const { view, writes } = setupAccounts(() => [{
      ...slack, attached: true, enabled: true, tools: ['a'], accounts, login_kept_here: true,
      shared_logins: [{ account: 'default', keepers: ['alpha', 'beta'] }],
    }])
    fireEvent.click(await view.findByRole('checkbox', { name: 'Slack 해제할 때 서비스에도 폐기 요청' }))
    for (const account of ['default', 'work']) {
      const detach = view.getByRole('button', { name: `Slack ${account} 계정 연결 해제` })
      await waitFor(() => expect(detach.getAttribute('aria-disabled')).toBe('false'))
      fireEvent.click(detach)
      await waitFor(() => expect(writes.at(-1)?.body).toMatchObject(account === 'default' ? { keeper: 'alpha' } : { account }))
    }
    expect(writes.map(write => write.body)).toEqual([
      { keeper: 'alpha', provider: 'slack' },
      { keeper: 'alpha', provider: 'slack', account: 'work', revoke: true },
    ])
  })

  it('says that nothing was revoked when a login it took for a shared one was this Keeper\'s own by then', async () => {
    const accounts = [
      { account: 'default', tool_count: 1, discovered_at: 1, shared: true },
      { account: 'work', tool_count: 1, discovered_at: 1 },
    ]
    const { view } = setupAccounts(() => [{
      ...slack, attached: true, enabled: true, tools: ['a'], accounts, login_kept_here: true,
      shared_logins: [{ account: 'default', keepers: ['alpha', 'beta'] }],
    }], undefined, { kind: 'not_asked' })
    fireEvent.click(await view.findByRole('checkbox', { name: 'Slack 해제할 때 서비스에도 폐기 요청' }))
    const problem = () => view.container.querySelector('.ap-error[role=alert]')
    expect(problem()).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Slack default 계정 연결 해제' }))
    await waitFor(() => expect(problem()).toBeTruthy())
  })

  it('makes one login for several Keepers', async () => {
    const popup = { closed: false, close: vi.fn(), location: { href: '' } }
    vi.spyOn(window, 'open').mockReturnValue(popup as unknown as Window)
    const { view, writes } = setupAccounts(() => [{ ...slack, attached: false, accounts: [], login_kept_here: true, several_accounts: true }])
    await openService(view.container, 'Slack')
    fireEvent.click(view.getByRole('button', { name: 'Slack 여러 Keeper로 로그인' }))
    fireEvent.click(await view.findByRole('checkbox', { name: /beta/ }))
    fireEvent.click(view.getByRole('button', { name: '로그인' }))
    await waitFor(() => expect(writes).toHaveLength(1))
    expect(writes[0]).toMatchObject({ path: '/api/v1/keepers/alpha/oauth-login', body: { provider: 'slack', keepers: ['beta'] } })
  })

  it('offers no revoke choice for a login that masc does not keep', async () => {
    const row = { ...slack, attached: true, enabled: true, tools: ['a'], accounts: [{ account: 'default', tool_count: 1, discovered_at: 1 }] }
    const { view } = setupAccounts(() => [{ ...row, login_kept_here: false }])
    await view.findByRole('button', { name: 'Slack 연결 해제' })
    expect(view.queryByRole('checkbox', { name: 'Slack 해제할 때 서비스에도 폐기 요청' })).toBeNull()
  })

  it('says which app each account logs in with and files an app under the account typed', async () => {
    const accounts = [
      { account: 'default', tool_count: 1, discovered_at: 1 },
      { account: 'home', tool_count: 1, discovered_at: 1 },
      { account: 'work', tool_count: 1, discovered_at: 1 },
    ]
    const apps = [
      { account: 'default', app_state: { kind: 'on_file' } },
      { account: 'work', app_state: { kind: 'on_file' } },
    ]
    const { view, writes } = setupAccounts(() => [{
      ...slack, attached: true, enabled: true, tools: ['a'], accounts, apps, login_kept_here: true,
      app_required: true, client_secret_required: true,
    }])
    const items = within(await view.findByRole('list', { name: 'Slack 계정' })).getAllByRole('listitem')
    expect(items.map(item => item.querySelector('[data-note=app]')?.getAttribute('data-app') ?? null))
      .toEqual([null, 'default', 'own'])
    fireEvent.click(view.getByRole('button', { name: 'Slack 앱 설정' }))
    const account = view.getByLabelText('계정') as HTMLInputElement
    expect(account.value).toBe('default')
    const choices = document.getElementById(account.getAttribute('list')!)!
    expect([...choices.querySelectorAll('option')].map(option => option.getAttribute('value'))).toEqual(['default', 'home', 'work'])
    fireEvent.input(view.getByLabelText('OAuth Client Secret'), { target: { value: 'another-app' } })
    fireEvent.input(account, { target: { value: 'home' } })
    fireEvent.input(view.getByLabelText('OAuth Client ID'), { target: { value: 'home-client' } })
    const secret = view.getByLabelText('OAuth Client Secret') as HTMLInputElement
    expect(secret.value).toBe('')
    expect(secret.checkValidity()).toBe(false)
    fireEvent.input(secret, { target: { value: 'home-fixture' } })
    fireEvent.click(view.getByRole('button', { name: '공용 앱 저장' }))
    await waitFor(() => expect(writes).toHaveLength(1))
    expect(writes[0]).toEqual({
      path: '/api/v1/keepers/oauth/client',
      body: { provider: 'slack', client_id: 'home-client', account: 'home', client_secret: 'home-fixture' },
    })
  })

  it('opens the linked service and leaves the saved restrictions in place without an explicit choice of all scopes', async () => {
    resetRouterForTests('/keepers/alpha/config?section=oauth&provider=slack')
    const { view, writes } = setupAccounts(() => [{
      ...slack, login_kept_here: true, app_required: true, client_secret_required: true,
      apps: [{ account: 'default', app_state: { kind: 'on_file', scope_state: 'restricted' } }],
    }])
    const save = async (action: 'keep' | 'erase' | 'all') => {
      fireEvent.click(await view.findByRole('button', { name: 'Slack 앱 설정' }))
      const form = view.getByRole('form', { name: 'Slack 앱 설정' })
      fireEvent.input(within(form).getByLabelText('OAuth Client ID'), { target: { value: 'existing' } })
      const scopes = within(form).getByLabelText<HTMLInputElement>('OAuth Scopes')
      const all = within(form).getByRole<HTMLInputElement>('checkbox', { name: '서비스가 공개한 전체 권한 요청' })
      expect(all.checked).toBe(false)
      if (action === 'erase') {
        fireEvent.input(scopes, { target: { value: 'search:read.public' } })
        fireEvent.input(scopes, { target: { value: '' } })
        expect(all.checked).toBe(false)
      } else if (action === 'all') {
        fireEvent.click(all)
        expect(scopes.disabled).toBe(true)
      }
      fireEvent.click(within(form).getByRole('button', { name: '공용 앱 저장' }))
      await waitFor(() => expect(form.isConnected).toBe(false))
    }
    await save('keep')
    await save('erase')
    await save('all')
    expect(writes.map(w => w.body)).toEqual([
      { provider: 'slack', client_id: 'existing' },
      { provider: 'slack', client_id: 'existing' },
      { provider: 'slack', client_id: 'existing', scopes: '' },
    ])
  })

  it.each(['work', 'default'])('repairs the %s app actually used by work and never attempts a login during repair', async owner => {
    const open = vi.fn()
    vi.stubGlobal('open', open)
    const damaged = { account: owner, app_state: { kind: 'problem', scope_state: 'unreadable' } }
    const { view, writes } = setupAccounts(() => [{
      ...slack, login_kept_here: true, app_required: true, client_secret_required: true,
      apps: owner === 'work' ? [{ account: 'default', app_state: { kind: 'on_file' } }, damaged] : [damaged],
      accounts: [{ account: 'work', tool_count: 2, discovered_at: 1, login_ended_at: 2 }],
    }])
    fireEvent.click(await view.findByRole('button', { name: 'Slack work 계정 다시 로그인' }))
    const form = await view.findByRole('form', { name: 'Slack 앱 설정' })
    const ui = within(form)
    expect(ui.getByLabelText<HTMLInputElement>('계정').value).toBe(owner)
    fireEvent.input(ui.getByLabelText('OAuth Client ID'), { target: { value: 'replacement' } })
    fireEvent.input(ui.getByLabelText('OAuth Client Secret'), { target: { value: 'new-secret' } })
    const save = ui.getByRole('button', { name: '공용 앱 교체' })
    fireEvent.click(save)
    expect(writes).toEqual([])
    const all = ui.getByRole('checkbox', { name: '서비스가 공개한 전체 권한 요청' })
    fireEvent.click(all)
    if (owner === 'work') {
      fireEvent.click(all)
      const scopes = ui.getByLabelText<HTMLInputElement>('OAuth Scopes')
      expect(scopes.checkValidity()).toBe(false)
      fireEvent.input(scopes, { target: { value: 'files:read' } })
    }
    fireEvent.click(save)
    await waitFor(() => expect(form.isConnected).toBe(false))
    expect(writes).toEqual([{
      path: '/api/v1/keepers/oauth/client',
      body: {
        provider: 'slack', client_id: 'replacement', client_secret: 'new-secret',
        ...(owner === 'work' ? { account: 'work', scopes: 'files:read' } : { scopes: '' }),
      },
    }])
    expect(open).not.toHaveBeenCalled()
  })

  it('fills a missing Slack secret without replacing the readable registration or removing its limits', async () => {
    const { view, writes } = setupAccounts(() => [{
      ...slack, login_kept_here: true, app_required: true, client_secret_required: true,
      apps: [{ account: 'default', app_state: { kind: 'problem', scope_state: 'restricted' } }],
    }])
    await openService(view.container, 'Slack')
    fireEvent.click(view.getByRole('button', { name: 'Slack 앱 설정' }))
    const form = view.getByRole('form', { name: 'Slack 앱 설정' })
    const ui = within(form)
    fireEvent.input(ui.getByLabelText('OAuth Client ID'), { target: { value: 'existing' } })
    fireEvent.input(ui.getByLabelText('OAuth Client Secret'), { target: { value: '   ' } })
    expect(ui.getByLabelText<HTMLInputElement>('OAuth Client Secret').checkValidity()).toBe(false)
    fireEvent.click(ui.getByRole('button', { name: '공용 앱 저장' }))
    expect(writes).toEqual([])
    fireEvent.input(ui.getByLabelText('OAuth Client Secret'), { target: { value: 'recovered' } })
    fireEvent.click(ui.getByRole('button', { name: '공용 앱 저장' }))
    await waitFor(() => expect(form.isConnected).toBe(false))
    expect(writes.map(w => w.body)).toEqual([{ provider: 'slack', client_id: 'existing', client_secret: 'recovered' }])
  })

  it('replaces an unreadable public app without a secret only when explicitly selected', async () => {
    const { view, writes } = setupAccounts(() => [{
      provider: 'publicapp', provider_label: 'Public', login_kept_here: true, app_required: true,
      apps: [{ account: 'default', app_state: { kind: 'problem', scope_state: 'unreadable' } }],
    }])
    await openService(view.container, 'Public')
    fireEvent.click(view.getByRole('button', { name: 'Public 앱 설정' }))
    const form = view.getByRole('form', { name: 'Public 앱 설정' })
    const ui = within(form)
    fireEvent.input(ui.getByLabelText('OAuth Client ID'), { target: { value: 'public-id' } })
    fireEvent.input(ui.getByLabelText('OAuth Scopes'), { target: { value: 'read' } })
    expect(ui.getByLabelText<HTMLInputElement>('OAuth Client Secret').checkValidity()).toBe(false)
    fireEvent.click(ui.getByRole('checkbox', { name: 'Client Secret이 없는 앱으로 교체' }))
    fireEvent.click(ui.getByRole('button', { name: '공용 앱 교체' }))
    await waitFor(() => expect(form.isConnected).toBe(false))
    expect(writes.map(w => w.body)).toEqual([{ provider: 'publicapp', client_id: 'public-id', client_secret: '', scopes: 'read' }])
  })

  it('says in the app form when the apps of other accounts could not be listed', async () => {
    const { view } = setupAccounts(() => [{
      ...slack,
      login_kept_here: true,
      apps: [{ account: 'default', app_state: { kind: 'none' } }],
      apps_problem: 'Permission denied',
    }])
    await openService(view.container, 'Slack')
    fireEvent.click(view.getByRole('button', { name: 'Slack 앱 설정' }))
    const alert = view.getByText(/다른 계정의 앱 목록을 읽지 못했습니다/).closest('[role=alert]')
    expect(alert?.textContent).toContain('Permission denied')
  })

  const account = { authenticated: true, login: 'reader' }
  const identity = { ok: true, keeper: 'alpha', hostname: 'git.example', stored: account, effective: account }

  it.each([
    ['verified', identity, true],
    ['another Keeper', { ...identity, keeper: 'beta' }, false],
    ['another host', { ...identity, hostname: 'github.com' }, false],
    ['revoked', { ...identity, stored: { authenticated: false } }, false],
    ['projected token refused', { ...identity, effective: { authenticated: false } }, false],
    ['different account', { ...identity, effective: { ...account, login: 'elsewhere' } }, false],
    ['missing account', { ...identity, effective: { authenticated: true } }, false],
    ['offline', null, false],
  ] as const)('attaches an existing gh login only after checking the selected identity (%s)', async (_why, receipt, accepted) => {
    const writes: unknown[] = []
    const checks: string[] = []
    const view = setup((url, init) => {
      if (init?.method === 'POST') {
        writes.push([url, init.body ? JSON.parse(String(init.body)) : null])
        return json({ keeper: 'alpha', provider: 'enterprise', attached: true })
      }
      if (url.includes('/github-identity')) {
        checks.push(url)
        return receipt ? json(receipt) : json({ error: 'unreachable' }, 400)
      }
      return json({ keeper: 'alpha', providers: [{
        provider: 'enterprise', provider_label: 'Company', login_kept_here: false,
        gh_hostname: 'git.example', attached: false,
      }] })
    })
    await openService(view.container, 'Company')
    fireEvent.click(await view.findByRole('button', { name: 'Company 기존 로그인으로 연결' }))
    await waitFor(() => expect(view.getByTestId('keeper-config-oauth-flow').textContent)
      .toContain(accepted ? 'completed' : 'failed'))
    expect(checks).toEqual(['/api/v1/keepers/alpha/github-identity?hostname=git.example'])
    expect(writes).toEqual(accepted ? [['/api/v1/keepers/alpha/oauth-login', {
      provider: 'enterprise', oauth: { github_login: { hostname: 'git.example', login: 'reader' } },
    }]] : [])
  })

  // An operator may declare another way for GitHub to sign in, so its name does not say which one it uses.
  it.each([
    ['GitHub with an app of the operator', { provider: 'github', provider_label: 'GitHub', login_kept_here: true },
      ['/oauth-login']],
    ['GitHub with a token the operator filed', { provider: 'github', provider_label: 'GitHub', login_kept_here: false },
      ['/oauth-login']],
    ['GitHub with the gh login of another host',
      { provider: 'github', provider_label: 'GitHub', login_kept_here: false, gh_hostname: 'git.example' },
      ['/github-login?hostname=git.example', '/oauth-login']],
    ['Figma Desktop, which has no login', { provider: 'figmadesktop', provider_label: 'Figma Desktop', login_kept_here: false },
      ['/oauth-login']],
  ] as const)('connects %s, and shows the app form only where an app is used', async (_way, service, calls) => {
    vi.spyOn(window, 'open').mockReturnValue(null)
    const posts: string[] = []
    const view = setup((url, init) => {
      if (init?.method !== 'POST') return json({ keeper: 'alpha', providers: [{ ...service, attached: false }] })
      posts.push(url.replace('/api/v1/keepers/alpha', ''))
      if (url.includes('/github-login')) {
        return new Response(
          'event: complete\ndata: {"observation":{"ok":true,"keeper":"alpha","hostname":"git.example","stored":{"authenticated":true,"login":"a"},"effective":{"authenticated":true,"login":"a"}}}\n\n',
          { headers: { 'Content-Type': 'text/event-stream' } },
        )
      }
      return json(service.login_kept_here
        ? { authorize_url: 'https://example.invalid/authorize', attempt_id: 'attempt-1', expires_in: 60 }
        : { keeper: 'alpha', provider: service.provider, attached: true })
    })
    await openService(view.container, service.provider_label)
    const appForm = view.queryByRole('button', { name: `${service.provider_label} 앱 설정` })
    expect(appForm !== null).toBe(service.login_kept_here)
    const action = 'gh_hostname' in service ? '새 기기 로그인' : '연결'
    fireEvent.click(view.getByRole('button', { name: `${service.provider_label} ${action}` }))
    await waitFor(() => expect(view.getByTestId('keeper-config-oauth-flow').textContent)
      .toContain(service.login_kept_here ? 'awaiting_user' : 'completed'))
    expect(posts).toEqual(calls)
  })

  it('refreshes one account\'s tools from its chip', async () => {
    const accounts = [
      { account: 'default', tool_count: 1, discovered_at: 1 },
      { account: 'work', tool_count: 1, discovered_at: 1 },
    ]
    const { view, writes } = setupAccounts(() => [{ ...slack, attached: true, enabled: true, tools: ['a'], accounts }])
    fireEvent.click(await view.findByRole('button', { name: 'Slack work 계정 도구 갱신' }))
    await waitFor(() => expect(writes).toHaveLength(1))
    expect(writes[0]).toEqual({ path: '/api/v1/keepers/alpha/identity-refresh', body: { provider: 'slack', account: 'work' } })
  })

  it('guards named-account refresh double-submit and clears accountBusy/clientBusy on sessionEpoch advance', async () => {
    const accounts = [
      { account: 'default', tool_count: 1, discovered_at: 1 },
      { account: 'work', tool_count: 1, discovered_at: 1 },
    ]
    let resolveRefresh: ((r: Response) => void) | null = null
    let resolveClient: ((r: Response) => void) | null = null
    const refreshPosts: unknown[] = []
    const clientPosts: unknown[] = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/config/schema')) return envelope(CONTEXT_AND_ACTIVATION_SCHEMA)
      if (isScheduledAutomationPageRead(url)) return json({ data: gqlScheduledAutomationPageData([]) })
      if (url.endsWith('/webhooks')) return json({ keeper: 'alpha', complete: true, connections: [] })
      if (url.includes('/graphql')) {
        return json({ data: {
          gateConnectors: [],
          keeperGroups: { __typename: 'KeeperGroupsSnapshot', groups: [], configuredKeeperNames: ['alpha'] },
        } })
      }
      if (url.endsWith('/composite')) return json({ secret_projection: { error: null, saved_env: [] } })
      if (url.includes('/attached-tools')) {
        return json({
          keeper: 'alpha',
          providers: [{
            ...slack, attached: true, enabled: true, tools: ['a'], accounts,
            login_kept_here: true, app_required: true, client_secret_required: true,
          }],
        })
      }
      const path = new URL(url, 'http://localhost').pathname
      if (path.endsWith('/identity-refresh') && init?.method === 'POST') {
        refreshPosts.push(JSON.parse(String(init.body)))
        return new Promise<Response>((resolve) => { resolveRefresh = resolve })
      }
      if (path.endsWith('/oauth/client') && init?.method === 'POST') {
        clientPosts.push(JSON.parse(String(init.body)))
        return new Promise<Response>((resolve) => { resolveClient = resolve })
      }
      return json({ ok: true })
    })
    const { view } = renderAlpha()
    const refreshWork = await view.findByRole('button', { name: 'Slack work 계정 도구 갱신' })

    // Same-tick double-click on named-account refresh fires only one POST
    fireEvent.click(refreshWork)
    fireEvent.click(refreshWork)
    await waitFor(() => expect(resolveRefresh).not.toBeNull())
    expect(refreshPosts).toHaveLength(1)
    expect(view.getByRole('button', { name: 'Slack default 계정 연결 해제' }).getAttribute('aria-disabled')).toBe('true')

    // Advancing sessionEpoch mid-flight clears accountBusy without waiting for stale response
    act(() => { bumpSessionEpoch() })
    await waitFor(() => {
      expect(view.getByRole('button', { name: 'Slack default 계정 연결 해제' }).getAttribute('aria-disabled')).toBe('false')
    })
    resolveRefresh!(json(refreshed('work')))

    // Opening OAuth client form, submitting, and advancing sessionEpoch clears clientBusy immediately
    fireEvent.click(view.getByRole('button', { name: 'Slack 앱 설정' }))
    fireEvent.input(view.getByLabelText('OAuth Client ID'), { target: { value: 'cid-1' } })
    fireEvent.input(view.getByLabelText('OAuth Client Secret'), { target: { value: 'csec-1' } })
    const saveClient = view.getByRole('button', { name: '공용 앱 저장' }) as HTMLButtonElement
    fireEvent.click(saveClient)
    fireEvent.click(saveClient)
    await waitFor(() => expect(resolveClient).not.toBeNull())
    expect(clientPosts).toHaveLength(1)
    expect(saveClient.getAttribute('aria-disabled')).toBe('true')

    act(() => { bumpSessionEpoch() })
    // The form went with the session that typed the secret. The next one opens its own while the old request hangs.
    expect(saveClient.isConnected).toBe(false)
    fireEvent.click(view.getByRole('button', { name: 'Slack 앱 설정' }))
    const clientId = view.getByLabelText('OAuth Client ID') as HTMLInputElement
    fireEvent.input(clientId, { target: { value: 'cid-2' } })
    expect(view.getByRole('button', { name: '공용 앱 저장' }).getAttribute('aria-disabled')).toBe('false')
    // The answer to the old request does not close it.
    await act(async () => { resolveClient!(json({ ok: true })) })
    expect(clientId.isConnected && clientId.value).toBe('cid-2')
  })

  it('drops stale named-account refresh settlement after an A->B->A lock toggle within the same epoch', async () => {
    const accounts = [
      { account: 'default', tool_count: 1, discovered_at: 1 },
      { account: 'work', tool_count: 1, discovered_at: 1 },
    ]
    const resolvers: Array<(r: Response) => void> = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/config/schema')) return envelope(CONTEXT_AND_ACTIVATION_SCHEMA)
      if (isScheduledAutomationPageRead(url)) return json({ data: gqlScheduledAutomationPageData([]) })
      if (url.endsWith('/webhooks')) return json({ keeper: 'alpha', complete: true, connections: [] })
      if (url.includes('/slack-guests')) return json({ grants: [], invitations: [], owner: { state: 'unregistered' } })
      if (url.includes('/graphql')) {
        return json({ data: {
          gateConnectors: [],
          keeperGroups: { __typename: 'KeeperGroupsSnapshot', groups: [], configuredKeeperNames: ['alpha'] },
        } })
      }
      if (url.endsWith('/composite')) return json({ secret_projection: { error: null, saved_env: [] } })
      if (url.includes('/attached-tools')) {
        return json({
          keeper: 'alpha',
          providers: [{ ...slack, attached: true, enabled: true, tools: ['a'], accounts }],
        })
      }
      const path = new URL(url, 'http://localhost').pathname
      if (path.endsWith('/identity-refresh') && init?.method === 'POST') {
        return new Promise<Response>((resolve) => { resolvers.push(resolve) })
      }
      return json({ ok: true })
    })

    const { view } = renderAlpha()
    fireEvent.click(await view.findByRole('button', { name: 'Slack work 계정 도구 갱신' }))
    await waitFor(() => expect(resolvers).toHaveLength(1))

    // A -> B -> A permission toggle within the same sessionEpoch resets busy state and reloads providers
    act(() => { authSession.value = makePlayerSession() })
    act(() => { authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-keeper-admin' }) })

    // Start Request 2 on the restored view
    fireEvent.click(await view.findByRole('button', { name: 'Slack work 계정 도구 갱신' }))
    await waitFor(() => expect(resolvers).toHaveLength(2))
    expect(view.getByRole('button', { name: 'Slack default 계정 연결 해제' }).getAttribute('aria-disabled')).toBe('true')

    // Stale Request 1 failing must neither surface an error alert nor unlock Request 2
    await act(async () => {
      resolvers[0]!(json({ error: { message: 'stale refresh error' } }, 400))
    })
    expect(within(view.getByTestId('keeper-service-logins')).queryByRole('alert')).toBeNull()
    expect(view.queryByRole('alert')).toBeNull()
    expect(view.queryByText(/stale refresh error/)).toBeNull()
    expect(view.getByRole('button', { name: 'Slack default 계정 연결 해제' }).getAttribute('aria-disabled')).toBe('true')

    // Settling Request 2 unlocks cleanly
    await act(async () => {
      resolvers[1]!(json(refreshed('work')))
    })
    await waitFor(() => {
      expect(view.getByRole('button', { name: 'Slack default 계정 연결 해제' }).getAttribute('aria-disabled')).toBe('false')
    })
  })

  it('suppresses toast and error when admin permission drops synchronously before an in-flight OAuth mutation resolves', async () => {
    resetShellStateForTests()
    const accounts = [
      { account: 'default', tool_count: 1, discovered_at: 1 },
      { account: 'work', tool_count: 1, discovered_at: 1 },
    ]
    let resolveRefresh: ((r: Response) => void) | null = null
    let resolveClient: ((r: Response) => void) | null = null
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/config/schema')) return envelope(CONTEXT_AND_ACTIVATION_SCHEMA)
      if (isScheduledAutomationPageRead(url)) return json({ data: gqlScheduledAutomationPageData([]) })
      if (url.endsWith('/webhooks')) return json({ keeper: 'alpha', complete: true, connections: [] })
      if (url.includes('/slack-guests')) return json({ grants: [], invitations: [], owner: { state: 'unregistered' } })
      if (url.includes('/graphql')) {
        return json({ data: {
          gateConnectors: [],
          keeperGroups: { __typename: 'KeeperGroupsSnapshot', groups: [], configuredKeeperNames: ['alpha'] },
        } })
      }
      if (url.endsWith('/composite')) return json({ secret_projection: { error: null, saved_env: [] } })
      if (url.includes('/attached-tools')) {
        return json({
          keeper: 'alpha',
          providers: [{
            ...slack, attached: true, enabled: true, tools: ['a'], accounts,
            login_kept_here: true, app_required: true, client_secret_required: true,
          }],
        })
      }
      const path = new URL(url, 'http://localhost').pathname
      if (path.endsWith('/identity-refresh') && init?.method === 'POST') {
        return new Promise<Response>((resolve) => { resolveRefresh = resolve })
      }
      if (path.endsWith('/oauth/client') && init?.method === 'POST') {
        return new Promise<Response>((resolve) => { resolveClient = resolve })
      }
      return json({ ok: true })
    })

    const { view } = renderAlpha()
    fireEvent.click(await view.findByRole('button', { name: 'Slack work 계정 도구 갱신' }))
    await waitFor(() => expect(resolveRefresh).not.toBeNull())

    // Same-epoch permission drop synchronously right before resolving the fetch (before React effect commits)
    await act(async () => {
      authSession.value = makePlayerSession()
      resolveRefresh!(json(refreshed('work')))
    })
    expect(shellToasts.value).toEqual([])
    expect(within(view.getByTestId('keeper-service-logins')).queryByRole('alert')).toBeNull()

    // Restore admin, submit OAuth client form, and drop permission synchronously before settlement
    act(() => {
      authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-keeper-admin' })
    })
    fireEvent.click(await view.findByRole('button', { name: 'Slack 앱 설정' }))
    fireEvent.input(view.getByLabelText('OAuth Client ID'), { target: { value: 'cid-perm' } })
    fireEvent.input(view.getByLabelText('OAuth Client Secret'), { target: { value: 'csec-perm' } })
    fireEvent.click(view.getByRole('button', { name: '공용 앱 저장' }))
    await waitFor(() => expect(resolveClient).not.toBeNull())

    await act(async () => {
      authSession.value = makePlayerSession()
      resolveClient!(json({ error: { message: 'late client failure' } }, 400))
    })
    expect(shellToasts.value).toEqual([])
    expect(view.queryByText(/late client failure/)).toBeNull()
  })

  it('KeeperWebhooksCard marks aria-invalid only for local key format errors and not for server save errors', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/keepers/maker/webhooks') {
        return json({
          keeper: 'maker',
          complete: true,
          connections: [{
            installation_id: 'webhook-maker',
            run_id: 'default',
            file_name: 'webhook-maker.toml',
            source_path: '/cfg/lane-addons/webhook-maker.toml',
            source_revision: 'b'.repeat(64),
            enabled: true,
            operator_authority: true,
            binding_id: 'inbound',
            direction: 'inbound',
            port: 'received',
            destination: null,
            endpoint_path: '/api/v1/lane-webhooks/webhook-maker/inbound',
            patchbay_jack: 'addon:default/webhook-maker.out.received',
            protocol: 'masc_v1',
            secret_name: 'inbound_key',
            timestamp_tolerance_seconds: null,
            deliver_when: {},
            credential_status: 'missing',
            can_provision: true,
          }],
        })
      }
      if (url === '/api/v1/keepers/maker/webhook-credentials' && init?.method === 'POST') {
        return json({ error: 'backend unavailable' }, 503)
      }
      return json({}, 404)
    }))
    const card = render(html`<${KeeperWebhooksCard} keeperName="maker" canManage=${true} />`)
    const approve = await card.findByTestId('keeper-webhook-approve-webhook-maker:inbound')
    fireEvent.click(approve)
    const input = card.getByLabelText('inbound 서명 키') as HTMLInputElement

    // Local key format validation (leading/trailing space on masc_v1) sets aria-invalid="true"
    fireEvent.input(input, { target: { value: ' leading-space ' } })
    expect(input.getAttribute('aria-invalid')).toBe('true')
    expect(input.getAttribute('aria-describedby')).toBeTruthy()

    // Format-valid key hitting a server/transport 503 keeps aria-describedby alert without aria-invalid
    fireEvent.input(input, { target: { value: 'a'.repeat(64) } })
    expect(input.getAttribute('aria-invalid')).toBeNull()
    fireEvent.submit(card.getByTestId('keeper-webhook-form-webhook-maker:inbound'))
    const alert = await card.findByRole('alert')
    expect(input.getAttribute('aria-invalid')).toBeNull()
    expect(input.getAttribute('aria-describedby')?.split(/\s+/)).toContain(alert.id)
  })

  it('offers another account only where the server says the service keeps several apart', async () => {
    const { view } = setupAccounts(() => [{ ...slack, attached: true, enabled: true, tools: [], accounts: [], several_accounts: false }])
    expect(await view.findByRole('switch', { name: 'Slack 사용' })).toBeTruthy()
    expect(view.queryByRole('button', { name: 'Slack 계정 추가' })).toBeNull()
  })

  it('edits and connects the saved named app without requiring a default app or retyping the name', async () => {
    const popup = { closed: false, close: vi.fn(), location: { href: '' } }
    vi.spyOn(window, 'open').mockReturnValue(popup as unknown as Window)
    const { view, writes } = setupAccounts(() => [
      {
        ...slack, login_kept_here: true, app_required: true, client_secret_required: true,
        apps: [{ account: 'default', app_state: { kind: 'none' } }, { account: 'work', app_state: { kind: 'on_file' } }],
      },
      { ...slack, provider: 'linear', provider_label: 'Linear' },
    ])
    await openService(view.container, 'Linear')
    expect(view.queryByRole('button', { name: 'Linear 계정 추가' })).toBeNull()
    await openService(view.container, 'Slack')
    expect(view.queryByText(/기본 계정으로 연결하려면/)).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Slack 앱 설정' }))
    const form = within(view.getByRole('form', { name: 'Slack 앱 설정' }))
    expect(form.getByLabelText<HTMLInputElement>('계정').value).toBe('work')
    fireEvent.click(form.getByRole('button', { name: '닫기' }))
    expect(writes).toEqual([])
    fireEvent.click(view.getByRole('button', { name: 'Slack work 계정으로 Keeper 연결' }))
    await waitFor(() => expect(writes).toHaveLength(1))
    expect(writes[0]).toMatchObject({ path: '/api/v1/keepers/alpha/oauth-login', body: { provider: 'slack', account: 'work' } })
  })

  it('shows one primary connection when a default app is also ready and lets an operator choose a named login', async () => {
    vi.spyOn(window, 'open').mockReturnValue(null)
    const { view, writes } = setupAccounts(() => [{
      ...slack, login_kept_here: true, app_required: true, mcp_url: 'https://mcp.slack.com/mcp',
      apps: ['default', 'work'].map(account => ({ account, app_state: { kind: 'on_file' } })),
    }])
    await openService(view.container, 'Slack')
    expect(view.getByRole('button', { name: 'Slack Keeper 연결' })).toBeTruthy()
    expect(view.queryByRole('button', { name: 'Slack work 계정으로 Keeper 연결' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Slack 다른 계정·공유' }))
    const form = within(view.getByRole('form', { name: 'Slack 계정 추가' }))
    fireEvent.input(form.getByLabelText('계정 이름'), { target: { value: 'work' } })
    fireEvent.click(form.getByRole('button', { name: '로그인' }))
    await waitFor(() => expect(writes).toHaveLength(1))
    expect(writes[0]).toEqual({ path: '/api/v1/keepers/alpha/oauth-login', body: { provider: 'slack', account: 'work' } })
  })

  it('keeps named app logins explicit and does not offer one over an unreadable account list', async () => {
    vi.spyOn(window, 'open').mockReturnValue(null)
    const provider = {
      ...slack, login_kept_here: true, app_required: true, client_secret_required: true,
      apps: [
        { account: 'default', app_state: { kind: 'none' } },
        { account: 'work', app_state: { kind: 'on_file' } },
        { account: 'home', app_state: { kind: 'on_file' } },
      ],
    }
    const { view, writes } = setupAccounts(() => [
      provider,
      { ...provider, provider: 'unreadable', provider_label: 'Other', accounts_problem: 'Permission denied' },
    ])
    expect(await view.findByRole('button', { name: 'Other 계정 추가' })).toBeTruthy()
    expect(view.queryByRole('button', { name: /Other .*계정으로 Keeper 연결/ })).toBeNull()
    await openService(view.container, 'Slack')
    expect(view.getByRole('button', { name: 'Slack work 계정으로 Keeper 연결' })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: 'Slack home 계정으로 Keeper 연결' }))
    await waitFor(() => expect(writes).toHaveLength(1))
    expect(writes[0]).toMatchObject({ path: '/api/v1/keepers/alpha/oauth-login', body: { provider: 'slack', account: 'home' } })
  })

  it('lists a service held only under another account as connected, not as one to connect', async () => {
    const { view } = setupAccounts(() => [{ ...slack, accounts: [{ account: 'work', tool_count: 2, discovered_at: 1 }] }])
    expect(await view.findByRole('list', { name: 'Slack 계정' })).toBeTruthy()
    expect(view.queryByRole('button', { name: /서비스 추가/ })).toBeNull()
    expect(view.queryByRole('button', { name: 'Slack 연결' })).toBeNull()
    expect(view.getByRole('button', { name: 'Slack 계정 추가' })).toBeTruthy()
  })

  it('names a new account before its login opens, refusing a name the server would not take', async () => {
    const popup = { closed: false, close: vi.fn(), location: { href: '' } }
    vi.spyOn(window, 'open').mockReturnValue(popup as unknown as Window)
    const { view, writes } = setupAccounts(() => [{
      ...slack,
      attached: true,
      enabled: true,
      tools: [],
      accounts: [{ account: 'default', tool_count: 0, discovered_at: 1 }],
    }])
    // One account: the row keeps its own refresh and detach, and draws no chips.
    expect(await view.findByRole('button', { name: 'Slack 연결 해제' })).toBeTruthy()
    expect(view.queryByRole('list', { name: 'Slack 계정' })).toBeNull()
    const opener = view.getByRole('button', { name: 'Slack 계정 추가' })
    fireEvent.click(opener)
    const formElement = view.getByRole('form', { name: 'Slack 계정 추가' })
    expect(opener.getAttribute('aria-controls')).toBe(formElement.id)
    const form = within(formElement)
    const name = form.getByLabelText('계정 이름')
    expect(document.activeElement).toBe(name)
    fireEvent.input(name, { target: { value: 'Work' } })
    fireEvent.click(form.getByRole('button', { name: '로그인' }))
    expect(form.getByRole('alert').textContent).toContain('영문 소문자')
    expect(name.getAttribute('aria-invalid')).toBe('true')
    expect(writes).toEqual([])
    fireEvent.input(name, { target: { value: 'work' } })
    fireEvent.click(form.getByRole('button', { name: '로그인' }))
    await waitFor(() => expect(writes).toHaveLength(1))
    expect(writes[0]).toEqual({ path: '/api/v1/keepers/alpha/oauth-login', body: { provider: 'slack', account: 'work' } })
    expect(view.queryByRole('form', { name: 'Slack 계정 추가' })).toBeNull()
    expect(document.activeElement).toBe(opener)
  })

  // Opens the add-account form of the Slack row and gives its name field and notes.
  async function openAddAccount(view: ReturnType<typeof setupAccounts>['view']) {
    fireEvent.click(await view.findByRole('button', { name: 'Slack 계정 추가' }))
    const formElement = view.getByRole('form', { name: 'Slack 계정 추가' })
    const name = within(formElement).getByLabelText('계정 이름')
    const suggested = () => {
      const listId = name.getAttribute('list')
      if (listId === null) return []
      return [...formElement.querySelectorAll(`datalist[id="${listId}"] option`)].map(option => option.getAttribute('value'))
    }
    const type = (value: string) => fireEvent.input(name, { target: { value } })
    const notes = () => [...formElement.querySelectorAll('[data-note]')].map(el => {
      const app = el.getAttribute('data-app')
      return app === null ? el.getAttribute('data-note') : `app:${app}`
    })
    return { name, suggested, type, notes }
  }

  const readyApps = [
    { account: 'default', app_state: { kind: 'on_file' } },
    { account: 'home', app_state: { kind: 'on_file' } },
    { account: 'work', app_state: { kind: 'on_file' } },
  ]

  it('offers names readied with an app, and says before the login which app a name takes and that a held one logs in again', async () => {
    const accounts = [
      { account: 'default', tool_count: 1, discovered_at: 1 },
      { account: 'home', tool_count: 1, discovered_at: 1 },
    ]
    const { view } = setupAccounts(() => [{ ...slack, attached: true, enabled: true, tools: ['a'], accounts, apps: readyApps }])
    const form = await openAddAccount(view)
    // `home` has an app but is held already, so only `work` is offered as new.
    expect(form.suggested()).toEqual(['work'])
    // A typo of the readied name is told it logs in with the default app.
    form.type('wrok')
    expect(form.notes()).toEqual(['app:default'])
    form.type('work')
    expect(form.notes()).toEqual(['app:own'])
    form.type('home')
    expect(form.notes()).toEqual(['held', 'app:own'])
    form.type('default')
    expect(form.notes()).toEqual(['held'])
    expect(form.name.getAttribute('aria-describedby')?.split(' ')).toHaveLength(2)
  })

  it('does not take accounts it could not list for none held', async () => {
    const { view } = setupAccounts(() => [{
      ...slack,
      attached: true,
      enabled: true,
      tools: ['a'],
      accounts: undefined,
      accounts_problem: 'Permission denied',
      apps: readyApps,
    }])
    const form = await openAddAccount(view)
    expect(form.suggested()).toEqual([])
    form.type('work')
    expect(form.notes()).toEqual(['held-unknown', 'app:own'])
    // The row says default is attached, which the failed list does not undo.
    form.type('default')
    expect(form.notes()).toEqual(['held'])
  })

  it('names the account a chip\'s refresh failed for', async () => {
    const accounts = [
      { account: 'default', tool_count: 1, discovered_at: 1 },
      { account: 'work', tool_count: 1, discovered_at: 1 },
    ]
    const { view } = setupAccounts(
      () => [{ ...slack, attached: true, enabled: true, tools: ['a'], accounts }],
      path => path.endsWith('/identity-refresh'),
    )
    fireEvent.click(await view.findByRole('button', { name: 'Slack work 계정 도구 갱신' }))
    const alert = (await view.findByText(/token revoked/)).closest('[role=alert]')
    expect(alert?.textContent).toContain('work')
  })

  it('returns focus to the add button when naming an account is cancelled', async () => {
    const { view } = setupAccounts(() => [{ ...slack, attached: true, enabled: true, tools: [], accounts: [] }])
    const opener = await view.findByRole('button', { name: 'Slack 계정 추가' })
    fireEvent.click(opener)
    fireEvent.click(within(view.getByRole('form', { name: 'Slack 계정 추가' })).getByRole('button', { name: '취소' }))
    expect(view.queryByRole('form', { name: 'Slack 계정 추가' })).toBeNull()
    expect(document.activeElement).toBe(opener)
  })

  it('keeps the shared app form accessible after a delayed rejection and an IME Escape', async () => {
    let answer!: (response: Response) => void
    const reply = new Promise<Response>(resolve => { answer = resolve })
    const view = setup(url => url.endsWith('/oauth/client') ? reply : json({ keeper: 'alpha', providers: [{ ...slack, login_kept_here: true }] }))
    await openService(view.container, 'Slack')
    const opener = view.getByRole('button', { name: 'Slack 앱 설정' })
    fireEvent.click(opener)
    const client = view.getByLabelText('OAuth Client ID')
    expect(document.activeElement).toBe(client)
    fireEvent.keyDown(client, { key: 'Escape', isComposing: true })
    expect(document.activeElement).toBe(client)
    fireEvent.input(client, { target: { value: 'demo-client' } })
    const save = view.getByRole('button', { name: '공용 앱 저장' })
    expect(view.getByLabelText('OAuth Client Secret').getAttribute('aria-describedby')).toBe(save.getAttribute('aria-describedby'))
    save.focus()
    fireEvent.click(save)
    expect(save.getAttribute('aria-disabled')).toBe('true')
    answer(json({ error: { message: 'invalid app' } }, 400))
    await waitFor(() => expect(save.getAttribute('aria-disabled')).toBe('false'))
    expect(document.activeElement).toBe(save)
    fireEvent.keyDown(save, { key: 'Escape' })
    expect(document.activeElement).toBe(opener)
  })

  it('guards default-account detach and switch per provider against concurrent clicks and blocks repeated Enter on detach', async () => {
    const writes: Array<{ path: string; body: unknown }> = []
    let resolveDisconnect!: (response: Response) => void
    const pendingDisconnect = new Promise<Response>((resolve) => { resolveDisconnect = resolve })

    const view = setup((url, init) => {
      if (url.includes('/attached-tools')) {
        return json({
          keeper: 'alpha',
          providers: [
            { ...github, attached: true, enabled: true, accounts: [{ account: 'default', tool_count: 1, discovered_at: 1 }] },
            { ...slack, attached: true, enabled: true, accounts: [{ account: 'default', tool_count: 1, discovered_at: 1 }] },
          ],
        })
      }
      const path = new URL(url, 'http://localhost').pathname
      if (init?.method === 'POST') writes.push({ path, body: JSON.parse(String(init.body ?? '{}')) })
      if (path.endsWith('/oauth/disconnect')) return pendingDisconnect
      if (path.endsWith('/identity-switch')) {
        return json({ ok: true, keeper: 'alpha', provider: 'slack', enabled: false })
      }
      return json({ ok: true })
    })

    const detachGithub = await view.findByRole('button', { name: 'GitHub 연결 해제' })
    const toggleGithub = view.getByRole('switch', { name: 'GitHub 사용' })

    // Repeated Enter on detach must be prevented to avoid accidental chain-detach
    expect(fireEvent.keyDown(detachGithub, { key: 'Enter', repeat: true })).toBe(false)
    expect(fireEvent.keyDown(detachGithub, { key: 'Enter', repeat: false })).toBe(true)

    // Start detaching GitHub: overlapping detach or switch on GitHub is blocked while in flight
    fireEvent.click(detachGithub)
    await waitFor(() => {
      expect(detachGithub.getAttribute('aria-busy')).toBe('true')
      expect(detachGithub.getAttribute('aria-disabled')).toBe('true')
      expect(toggleGithub.getAttribute('aria-busy')).toBe('true')
    })
    fireEvent.click(detachGithub)
    fireEvent.click(toggleGithub)
    expect(writes.filter((w) => (w.body as { provider?: string }).provider === 'github')).toHaveLength(1)

    // Another provider (Slack) stays independent and actionable while GitHub is busy
    await openService(view.container, 'Slack')
    const toggleSlack = view.getByRole('switch', { name: 'Slack 사용' })
    expect(view.getByRole('button', { name: 'Slack 연결 해제' }).getAttribute('aria-busy')).toBe('false')
    expect(toggleSlack.getAttribute('aria-busy')).toBe('false')
    fireEvent.click(toggleSlack)
    await waitFor(() => {
      expect(writes.some((w) => (w.body as { provider?: string }).provider === 'slack')).toBe(true)
    })

    await openService(view.container, 'GitHub')
    const busy = () => [
      view.getByRole('button', { name: 'GitHub 연결 해제' }),
      view.getByRole('switch', { name: 'GitHub 사용' }),
    ].map(control => control.getAttribute('aria-busy'))
    expect(busy()).toEqual(['true', 'true'])
    await act(async () => {
      resolveDisconnect(json(detachment('alpha', 'github')))
    })
    await waitFor(() => expect(busy()).toEqual(['false', 'false']))
  })

  it('opens the app form with the service it is for, and leaves the others free', async () => {
    const service = { attached: false, login_kept_here: true }
    const view = setup(() => json({ keeper: 'alpha', providers: [
      { ...service, provider: 'linear', provider_label: 'Linear' },
      { ...service, provider: 'notion', provider_label: 'Notion' },
    ] }))
    await openService(view.container, 'Linear')
    fireEvent.click(view.getByRole('button', { name: 'Linear 앱 설정' }))
    fireEvent.input(view.getByLabelText('OAuth Client ID'), { target: { value: 'half-typed' } })
    await openService(view.container, 'Notion')
    expect(view.queryByRole('form')).toBeNull()
    const clientId = () => view.getByLabelText('OAuth Client ID') as HTMLInputElement
    fireEvent.click(view.getByRole('button', { name: 'Notion 앱 설정' }))
    expect(clientId().value).toBe('')
    expect(document.activeElement).toBe(clientId())
    fireEvent.input(clientId(), { target: { value: 'for-notion' } })
    await openService(view.container, 'Linear')
    expect(clientId().value).toBe('half-typed')
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    expect(document.activeElement).toBe(view.getByRole('button', { name: 'Linear 앱 설정' }))
    await openService(view.container, 'Notion')
    expect(clientId().value).toBe('for-notion')
    // The next session finds neither the text nor the secret of this one.
    act(() => { bumpSessionEpoch() })
    expect(view.queryByLabelText('OAuth Client ID')).toBeNull()
    expect((await view.findByRole('button', { name: 'Notion 앱 설정' }) as HTMLButtonElement).disabled).toBe(false)
  })

  it('closes the forms of the app that was saved and leaves the reader of another form where they are', async () => {
    let answer!: (response: Response) => void
    const reply = new Promise<Response>(resolve => { answer = resolve })
    const service = (provider: string, client_group?: string) =>
      ({ provider, provider_label: provider, client_group, attached: false, login_kept_here: true })
    const view = setup(url => url.endsWith('/oauth/client') ? reply
      : json({ keeper: 'alpha', providers: [service('mail', 'office'), service('drive', 'office'), service('notes')] }))
    const clientId = () => view.queryByLabelText('OAuth Client ID') as HTMLInputElement | null
    for (const name of ['mail', 'notes', 'drive']) {
      await openService(view.container, name)
      fireEvent.click(view.getByRole('button', { name: `${name} 앱 설정` }))
      fireEvent.input(clientId()!, { target: { value: `from-${name}` } })
    }
    fireEvent.click(view.getByRole('button', { name: '공용 앱 저장' }))
    await openService(view.container, 'notes')
    const elsewhere = view.getByRole('button', { name: '닫기' })
    await act(async () => { answer(json({ ok: true })) })
    await waitFor(() => expect(elsewhere.matches(':disabled')).toBe(false))
    expect(clientId()!.value).toBe('from-notes')
    expect(document.activeElement).not.toBe(clientId())
    // Both save the app of one group. What was typed for it before is older than what was saved.
    for (const name of ['mail', 'drive']) {
      await openService(view.container, name)
      expect(clientId()).toBeNull()
    }
  })

  it('does not call a service on or off while its switch cannot be read', async () => {
    const view = setup(() => json({ keeper: 'alpha', providers: [
      { ...slack, attached: true, tools: ['a'], switch_problem: 'the switch file is not read' },
    ] }))
    const detail = await view.findByRole('group', { name: 'Slack' })
    expect(within(detail).getByText(/the switch file is not read/)).toBeTruthy()
    expect(within(detail).queryByRole('switch')).toBeNull()
  })

  it('opens no other service for a link to one that is not there', async () => {
    resetRouterForTests('/keepers/alpha/config?section=oauth&provider=retired')
    const view = setup(() => json({ keeper: 'alpha', providers: [{ ...slack, attached: true, tools: ['a'] }] }))
    expect((await view.findByTestId('linked-item-absent')).textContent).toContain('retired')
    expect(view.queryByRole('group', { name: 'Slack' })).toBeNull()
    await openService(view.container, 'Slack')
    expect(view.getByRole('group', { name: 'Slack' })).toBeTruthy()
    expect(view.queryByTestId('linked-item-absent')).toBeNull()
  })

  it('stays with a service once its login works again, and opens the linked one each time a link is followed', async () => {
    let ended = true
    const view = setup(url => {
      if (url.includes('/identity-refresh')) {
        ended = false
        return json(refreshed('default'))
      }
      const account = { account: 'default', tool_count: 1, discovered_at: 1 }
      return json({ keeper: 'alpha', providers: [
        { ...github, enabled: true, tools: ['a'], accounts: [account] },
        { ...slack, attached: true, enabled: true, tools: ['a'], accounts: [ended ? { ...account, login_ended_at: 1 } : account] },
      ] })
    })
    const shown = () => view.getAllByRole('group').map(group => group.getAttribute('aria-label'))
    fireEvent.click(await view.findByRole('button', { name: 'Slack 도구 갱신' }))
    await waitFor(() => expect(view.queryByRole('button', { name: 'Slack 다시 로그인' })).toBeNull())
    expect(shown()).toContain('Slack')

    act(() => { navigate('/keepers/alpha/config?section=oauth&provider=github') })
    expect(await view.findByRole('group', { name: 'GitHub' })).toBeTruthy()
    await openService(view.container, 'Slack')
    act(() => { navigate('/keepers/alpha/config?section=oauth&provider=github') })
    await waitFor(() => expect(shown()).toContain('GitHub'))
  })

  it('comes back to the service that was open after another tab was looked at', async () => {
    const view = setup(url => json(url.endsWith('/composite')
      ? { secret_projection: { error: null, saved_env: [] } }
      : { keeper: 'alpha', providers: [github, { ...slack, attached: true }, { ...slack, provider: 'linear', provider_label: 'Linear', attached: true }] }))
    const comeBack = async (name: string) => {
      openKeeperSettings('alpha', 'secrets')
      expect(view.queryByRole('group', { name })).toBeNull()
      openKeeperSettings('alpha', 'services')
      expect(await view.findByRole('group', { name })).toBeTruthy()
    }
    await openService(view.container, 'Linear')
    await comeBack('Linear')
    act(() => { navigate('/keepers/alpha/config?section=oauth&provider=slack') })
    await view.findByRole('group', { name: 'Slack' })
    await comeBack('Slack')
  })
})

const groups = (view: { readonly container: HTMLElement }) => [...view.container.querySelectorAll<HTMLElement>('[data-group]')]

describe('KeeperConfigTab categories', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-keeper-admin' })
    resetRouterForTests('/keepers/alpha/config?section=routing_failover')
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
    resetRouterForTests()
  })

  it('skips empty groups even on a deep link and saves the changes of the others together', async () => {
    const voice = keeperField('voice_always_allow', 'boolean', false)
    const stats = keeperField('telemetry_feedback_enabled', 'boolean', true)
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [
        category('routing_failover', []),
        category('economy_connectors', [voice]),
        category('memory_knowledge', []),
        category('observability_ops', [stats]),
      ],
    }) })
    const { view, preview } = renderAlpha()
    const voiceSelect = await view.findByLabelText(nameOf(voice))
    expect(groups(view)).toHaveLength(2)
    fireEvent.change(voiceSelect, { target: { value: 'true' } })
    fireEvent.change(view.getByLabelText(nameOf(stats)), { target: { value: 'false' } })
    preview()
    await waitFor(() => expect(api.patchBodies[0]?.changes).toEqual([
      { op: 'set_bool', table: 'keeper', key: voice.key, full_key: voice.full_key, value: true },
      { op: 'set_bool', table: 'keeper', key: stats.key, full_key: stats.full_key, value: false },
    ]))
  })

  it('links visible labels and errors to their controls and lets a user correct a draft in another group', async () => {
    const size = keeperField('max_context_override', 'integer', 8192)
    const voice = keeperField('voice_always_allow', 'boolean', false)
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('config', [size]), category('voice', [voice])],
    }) })
    const { view, contextInput, apply } = renderAlpha()
    const form = within(view.getByRole('region', { name: '지시문 · 동작' }))
    const input = await contextInput() as HTMLInputElement
    expect(input.labels?.[0]?.control).toBe(input)
    expect(view.getByRole('textbox', { name: '컨텍스트 크기 (토큰)' })).toBe(input)
    fireEvent.input(input, { target: { value: '123x' } })
    expect(input.getAttribute('aria-invalid')).toBe('true')
    const description = input.getAttribute('aria-describedby')!.split(' ').map((id) => document.getElementById(id)!)
    const problemAlert = form.getByRole('alert')
    expect(problemAlert.textContent).toContain('컨텍스트 크기 (토큰)')
    expect(problemAlert.querySelector('.sr-only')?.textContent).toContain('컨텍스트 크기 (토큰)')
    expect(problemAlert.textContent).toContain('정수를 입력하세요.')
    expect(description.some((node) => problemAlert.contains(node))).toBe(true)
    expect(description.some((node) => node.closest('.kp-config-info'))).toBe(true)
    apply()
    expect(api.patchBodies).toHaveLength(0)
    fireEvent.click(view.getByRole('button', { name: /컨텍스트 크기.*수정/ }))
    const restored = await contextInput()
    expect(document.activeElement).toBe(restored)
    fireEvent.input(restored, { target: { value: '4096' } })
    expect(restored.hasAttribute('aria-invalid')).toBe(false)
    expect(form.queryByRole('alert')).toBeNull()
    apply()
    await waitFor(() => expect(api.patchBodies[0]?.changes).toMatchObject([{ full_key: size.full_key, value: 4096 }]))
  })

  it('draws a group while it holds a field, also one that was empty before', async () => {
    const future = keeperField('future_option', 'string', 'original')
    let categories = [category('routing_failover', []), category('extra', [future])]
    const api = stubConfigApi({ readSchema: () => envelope({ ...CONTEXT_AND_ACTIVATION_SCHEMA, categories }) })
    const { view } = renderAlpha()
    await view.findByLabelText(nameOf(future))
    const reload = view.getByRole('button', { name: '설정 새로고침' })
    const kept = { ...keeperField('name', 'string', 'alpha'), writable: false }
    categories = [category('routing_failover', [kept]), category('extra', [])]
    fireEvent.click(reload)
    await waitFor(() => expect(groups(view).map((group) => group.textContent)).toEqual([expect.stringContaining('alpha')]))
    expect(view.queryByLabelText(nameOf(future))).toBeNull()
    expect(view.queryByRole('button', { name: '저장' })).toBeNull()
    categories = [category('extra', [])]
    fireEvent.click(reload)
    await waitFor(() => expect(groups(view)).toEqual([]))
    expect(api.patchBodies).toHaveLength(0)
  })

  it('can declare Docker even when the schema projects it as default, without inventing other choices', async () => {
    const profile = { ...keeperField('sandbox_profile', 'enum', 'docker'), default_value: 'docker', provenance: 'default', value_state: 'inherited', enum_values: ['docker', 'microvm'] }
    const network = { ...keeperField('network_mode', 'enum', 'none'), policy_backends: [], default_value: 'none', provenance: 'default', value_state: 'inherited', enum_values: ['none', 'inherit'] }
    const native = { ...keeperField('native', 'enum', null, 'keeper.tools'), provenance: 'default', value_state: 'inherited', enum_values: ['none', 'read'] }
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('sandbox_infra', [profile, network, native])],
    }) })
    const { view, preview } = renderAlpha()
    const toggle = await view.findByTestId('keeper-config-defaults-toggle')
    expect(view.queryByLabelText(nameOf(profile))).toBeNull()
    fireEvent.click(toggle)
    for (const field of [profile, network, native]) {
      const selector = await view.findByLabelText(nameOf(field)) as HTMLSelectElement
      expect(selector.value).toBe('')
    }
    fireEvent.change(view.getByLabelText(nameOf(profile)), { target: { value: 'docker' } })
    preview()
    await waitFor(() => expect(api.patchBodies[0]?.changes).toEqual([
      { op: 'set_string', table: 'keeper', key: profile.key, full_key: profile.full_key, value: 'docker' },
    ]))
  })

  it('clears Docker overrides without sending blank sizes, zero limits or unrelated changes', async () => {
    const limits = [
      keeperField('docker_memory', 'string', '512m'),
      keeperField('docker_pids_limit', 'integer', 96),
      keeperField('docker_nofile_limit', 'integer', 4096),
      keeperField('docker_tmpfs_size', 'string', '64m'),
    ]
    const image = keeperField('sandbox_image', 'string', 'builder')
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('sandbox_infra', [image, ...limits])],
    }) })
    const { view, preview } = renderAlpha()
    for (const field of limits) {
      fireEvent.input(await view.findByLabelText(nameOf(field)), { target: { value: '' } })
    }
    const defaults = view.getAllByRole('link').filter((link) =>
      link.getAttribute('href') === `#${settingsPagePath('sandbox', 'container')}`)
    expect(defaults).toHaveLength(1)
    expect(defaults[0]?.getAttribute('target')).toBe('_blank')
    preview()
    await waitFor(() => expect(api.patchBodies[0]).toMatchObject({
      dry_run: true,
      changes: limits.map(({ table, key, full_key }) => ({ op: 'remove', table, key, full_key })),
    }))
    for (const change of api.patchBodies[0]?.changes ?? []) expect(change).not.toHaveProperty('value')
  })

  it('finds workspace defaults with no override yet and drops a cleared unsaved edit', async () => {
    const field = { ...keeperField('docker_pids_limit', 'integer', null), provenance: 'default', value_state: 'optional_unset' }
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA, categories: [category('sandbox_infra', [field])],
    }) })
    const { view } = renderAlpha()
    const defaults = await view.findByTestId('keeper-config-defaults-disclosure')
    fireEvent.click(within(defaults).getByRole('button'))
    const count = within(defaults).getByLabelText(nameOf(field))
    const link = within(defaults).getByRole('link')
    expect(link.getAttribute('href')).toBe(`#${settingsPagePath('sandbox', 'container')}`)
    fireEvent.input(count, { target: { value: '64' } })
    const save = view.getByRole('button', { name: '저장' })
    expect(save.matches(':enabled')).toBe(true)
    fireEvent.input(count, { target: { value: '' } })
    expect(save.matches(':disabled')).toBe(true)
    fireEvent.click(save)
    expect(api.patchBodies).toHaveLength(0)
  })

  it('blocks the entire save outside the offered range, then writes sizes and counts with their types', async () => {
    const memory = keeperField('docker_memory', 'string', null)
    const pids = { ...keeperField('docker_pids_limit', 'integer', null),
      range: { kind: 'integer', min_inclusive: 32, max_inclusive: 241 } }
    const files = { ...keeperField('docker_nofile_limit', 'integer', 4096),
      range: { kind: 'integer', min_inclusive: 1024, max_inclusive: null } }
    const tmp = keeperField('docker_tmpfs_size', 'string', '64m')
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('sandbox_infra', [memory, pids, files, tmp])],
    }) })
    const { view, preview, apply } = renderAlpha()
    const edit = (field: { readonly full_key: string }, value: string) =>
      fireEvent.input(view.getByLabelText(nameOf(field)), { target: { value } })
    await view.findByLabelText(nameOf(memory))
    edit(memory, '2g')
    edit(tmp, '128m')
    edit(files, '1023')
    edit(pids, '31')
    preview()
    expect(view.getByLabelText(nameOf(pids)).getAttribute('aria-invalid')).toBe('true')
    expect(view.getByLabelText(nameOf(files)).getAttribute('aria-invalid')).toBe('true')
    edit(files, '1024')
    edit(pids, '31.99999999999999999')
    apply()
    expect(view.getByLabelText(nameOf(pids)).getAttribute('aria-invalid')).toBe('true')
    edit(pids, '242')
    apply()
    expect(api.patchBodies).toHaveLength(0)
    expect(view.getByLabelText(nameOf(pids)).getAttribute('aria-invalid')).toBe('true')
    edit(pids, '2.410e2')
    apply()
    await waitFor(() => expect(api.patchBodies[0]).toMatchObject({
      dry_run: false, expected_sha256: 'sha-before',
      changes: [
        { op: 'set_string', full_key: memory.full_key, value: '2g' },
        { op: 'set_int', full_key: pids.full_key, value: 241 },
        { op: 'set_int', full_key: files.full_key, value: 1024 },
        { op: 'set_string', full_key: tmp.full_key, value: '128m' },
      ],
    }))
  })

  it('keeps a pending removal and a rejected size together until a corrected save', async () => {
    const memory = keeperField('docker_memory', 'string', '512m')
    const tmp = keeperField('docker_tmpfs_size', 'string', '64m')
    let reject = true
    const api = stubConfigApi({
      readSchema: () => envelope({
        ...CONTEXT_AND_ACTIVATION_SCHEMA,
        categories: [category('sandbox_infra', [memory, tmp])],
      }),
      patchStatus: () => reject ? 422 : undefined,
    })
    const { view, apply } = renderAlpha()
    const size = await view.findByLabelText(nameOf(tmp))
    fireEvent.input(view.getByLabelText(nameOf(memory)), { target: { value: '' } })
    fireEvent.input(size, { target: { value: '0m' } })
    apply()
    await view.findByText('rejected preview')
    const cleared = view.getByLabelText(nameOf(memory))
    const rejected = view.getByLabelText(nameOf(tmp))
    if (!(cleared instanceof HTMLInputElement && rejected instanceof HTMLInputElement)) {
      throw new Error('Expected both size inputs after the rejected save')
    }
    expect(cleared.value).toBe('')
    expect(rejected.value).toBe('0m')
    reject = false
    fireEvent.input(rejected, { target: { value: '128m' } })
    apply()
    await waitFor(() => expect(api.patchBodies).toMatchObject(['0m', '128m'].map(value => ({
      dry_run: false, expected_sha256: 'sha-before',
      changes: [
        { op: 'remove', full_key: memory.full_key },
        { op: 'set_string', full_key: tmp.full_key, value },
      ],
    }))))
  })

  it('keeps exclusive limits open and leaves untouched out-of-range fields alone', async () => {
    const ratio = { ...keeperField('ratio', 'float', 0.5),
      range: { kind: 'float', min_inclusive: null, max_inclusive: null, min_exclusive: 0, max_exclusive: 1 } }
    const unedited = { ...keeperField('max_context_override', 'integer', 100),
      range: { kind: 'integer', min_inclusive: 200, max_inclusive: null } }
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('config', [ratio, unedited])],
    }) })
    const { view, preview } = renderAlpha()
    const input = await view.findByLabelText(nameOf(ratio))
    for (const value of ['0', '1']) {
      fireEvent.input(input, { target: { value } })
      expect(input.getAttribute('aria-invalid')).toBe('true')
      preview()
    }
    expect(api.patchBodies).toHaveLength(0)
    fireEvent.input(input, { target: { value: '0.25' } })
    preview()
    await waitFor(() => expect(api.patchBodies[0]?.changes).toMatchObject([
      { op: 'set_float', full_key: ratio.full_key, value: 0.25 },
    ]))
  })

  it('removes cleared overrides and distinguishes an empty allow list from an omitted one', async () => {
    const skills = { ...keeperField('names', 'string_list', [], 'keeper.skills'), provenance: 'default' }
    const tools = keeperField('attached_allow', 'string_list', [], 'keeper.tools')
    const backend = { ...keeperField('microvm_backend', 'enum', 'apple_container'), enum_values: ['apple_container'] }
    const context = keeperField('max_context_override', 'integer', 8192)
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('config', [skills, tools, backend, context])],
    }) })
    const { view, preview } = renderAlpha()
    expect(await view.findByLabelText(nameOf(tools))).toBeTruthy()
    expect(view.queryByRole('textbox', { name: nameOf(skills) })).toBeNull()
    fireEvent.click(view.getByRole('checkbox', { name: '스킬 목록으로 제한' }))
    fireEvent.click(view.getByRole('checkbox', { name: '허용할 연동 도구 목록으로 제한' }))
    fireEvent.change(view.getByLabelText(nameOf(backend)), { target: { value: '' } })
    fireEvent.input(view.getByLabelText(nameOf(context)), { target: { value: '' } })
    preview()
    await waitFor(() => expect(api.patchBodies[0]?.changes).toEqual([
      { op: 'set_string_array', table: skills.table, key: skills.key, full_key: skills.full_key, value: [] },
      ...[tools, backend, context].map(({ table, key, full_key }) => ({ op: 'remove', table, key, full_key })),
    ]))
  })

  it('keeps a TOML edit on Escape or a failed reload, and drops it only after a confirmed read succeeds', async () => {
    let reads = 0
    const api = stubConfigApi({ readSchema: () => ++reads === 2
      ? json({ error: { message: 'offline' } }, 503)
      : envelope(CONTEXT_AND_ACTIVATION_SCHEMA) })
    const { view, contextInput } = renderAlpha()
    const input = await contextInput() as HTMLInputElement
    const refresh = view.getByRole('button', { name: '설정 새로고침' })
    fireEvent.input(input, { target: { value: '8192' } })
    fireEvent.click(refresh)
    const dialog = view.getByRole('dialog')
    const cancel = within(dialog).getByRole('button', { name: '계속 편집' })
    expect(document.activeElement).toBe(cancel)
    expect(refresh.getAttribute('aria-busy')).toBe('false')
    fireEvent.click(within(dialog).getByRole('button', { name: '버리고 새로고침' }), { detail: 2 })
    expect(reads).toBe(1)
    expect(view.getByRole('dialog')).toBe(dialog)
    fireEvent.keyDown(cancel, { key: 'Escape' })
    expect(view.queryByRole('dialog')).toBeNull()
    expect(document.activeElement).toBe(refresh)
    expect(reads).toBe(1)
    expect(input.value).toBe('8192')

    const confirm = () => {
      fireEvent.click(refresh)
      fireEvent.click(within(view.getByRole('dialog')).getByRole('button', { name: '버리고 새로고침' }))
    }
    confirm()
    await view.findByText(/offline/)
    expect(input.value).toBe('8192')
    expect(input.matches(':disabled')).toBe(false)
    confirm()
    await waitFor(() => expect(input.value).toBe('400'))
    expect(document.activeElement).toBe(refresh)
    expect(reads).toBe(3)
    expect(api.patchBodies).toHaveLength(0)
  })

  it('protects names typed into a list that has since been switched off', async () => {
    const skills = { ...keeperField('names', 'string_list', [], 'keeper.skills'), provenance: 'default' }
    stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA, categories: [category('skills', [skills])],
    }) })
    const { view } = renderAlpha()
    const limit = await view.findByRole('checkbox')
    fireEvent.click(limit)
    fireEvent.input(view.getByLabelText(nameOf(skills)), { target: { value: 'review' } })
    fireEvent.click(limit)
    fireEvent.click(view.getByRole('button', { name: '설정 새로고침' }))
    fireEvent.click(within(view.getByRole('dialog')).getByRole('button', { name: '계속 편집' }))
    fireEvent.click(limit)
    expect((view.getByLabelText(nameOf(skills)) as HTMLInputElement).value).toBe('review')
  })

  it('locks edits from apply through readback and retires the submitted revision if that read fails', async () => {
    let answer!: (response: Response) => void
    const held = new Promise<Response>((resolve) => { answer = resolve })
    let reads = 0
    const api = stubConfigApi({
      holdPatchReply: true,
      readSchema: () => ++reads === 2 ? held : envelope(CONTEXT_AND_ACTIVATION_SCHEMA),
    })
    const { view, contextInput, apply } = renderAlpha()
    const input = await contextInput()
    fireEvent.input(input, { target: { value: '8192' } })
    view.getByRole('button', { name: '저장' }).focus()
    apply()
    await waitFor(() => expect(api.patchBodies).toHaveLength(1))
    expect(input.matches(':disabled')).toBe(true)
    expect(view.getByRole('button', { name: '설정 새로고침' }).matches(':disabled')).toBe(true)
    api.releasePatchReplies()
    await waitFor(() => expect(reads).toBe(2))
    expect(input.matches(':disabled')).toBe(true)
    answer(json({ error: { code: 'store_unavailable', message: 'offline' } }, 503))
    await waitFor(() => expect(view.container.querySelector('[data-revision]')).toBeNull())
    expect(view.getByText('저장했습니다.')).toBeTruthy()
    expect(document.activeElement!.contains(within(view.getByRole('region', { name: '지시문 · 동작' })).getByRole('alert'))).toBe(true)
    expect(view.queryByRole('button', { name: '저장' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '설정 새로고침' }))
    expect((await contextInput()).matches(':disabled')).toBe(false)
    expect(view.getByText('저장했습니다.')).toBeTruthy()
    expect(api.patchBodies).toHaveLength(1)
  })

  it('keeps unsaved names when switching a list off and enabling it again', async () => {
    const tools = keeperField('attached_allow', 'string_list', ['a', 'b'], 'keeper.tools')
    const skills = { ...keeperField('names', 'string_list', [], 'keeper.skills'), provenance: 'default' }
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('tools', [tools]), category('skills', [skills])],
    }) })
    const { view, preview } = renderAlpha()
    fireEvent.input(await view.findByLabelText(nameOf(tools)), { target: { value: 'a' } })
    const limit = (group: 0 | 1) => fireEvent.click(within(groups(view)[group]!).getByRole('checkbox'))
    limit(0)
    limit(1)
    fireEvent.input(view.getByLabelText(nameOf(skills)), { target: { value: 'review, net' } })
    limit(1)
    limit(0)
    limit(1)
    preview()
    await waitFor(() => expect(api.patchBodies[0]?.changes).toEqual([
      { op: 'set_string_array', table: tools.table, key: tools.key, full_key: tools.full_key, value: ['a'] },
      { op: 'set_string_array', table: skills.table, key: skills.key, full_key: skills.full_key, value: ['review', 'net'] },
    ]))
  })

  it('keeps a missing group visible, previews a replacement and removes membership only when cleared', async () => {
    const group = { ...keeperField('group', 'enum', 'former'), enum_values: ['editors', 'empty'] }
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('keepers_autonomy', [group])],
    }) })
    const { view, preview, apply } = renderAlpha()
    const picker = await view.findByRole('combobox', { name: nameOf(group) }) as HTMLSelectElement
    expect(picker.value).toBe('former')
    expect(picker.selectedOptions[0]?.disabled).toBe(true)
    fireEvent.change(picker, { target: { value: 'empty' } })
    expect(api.patchBodies).toHaveLength(0)
    preview()
    await waitFor(() => expect(api.patchBodies[0]).toMatchObject({
      dry_run: true, changes: [{ op: 'set_string', full_key: group.full_key, value: 'empty' }],
    }))
    await waitFor(() => expect(picker.matches(':disabled')).toBe(false))
    fireEvent.change(picker, { target: { value: '' } })
    apply()
    await waitFor(() => expect(api.patchBodies[1]).toMatchObject({
      dry_run: false, changes: [{ op: 'remove', full_key: group.full_key }],
    }))
  })

  it('requires a listed connection when switching to SSH with a missing endpoint', async () => {
    const profile = { ...keeperField('sandbox_profile', 'enum', 'docker'), enum_values: ['docker', 'remote_ssh'] }
    const network = { ...keeperField('network_mode', 'enum', 'inherit'), policy_backends: [], enum_values: ['none', 'inherit'] }
    const endpoint = { ...keeperField('remote_endpoint', 'enum', 'former'), enum_values: ['builder'], workspace_pools: ['builder'] }
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('sandbox_infra', [profile, network, endpoint])],
    }) })
    const { view, apply } = renderAlpha()
    fireEvent.change(await view.findByLabelText(nameOf(profile)), { target: { value: 'remote_ssh' } })
    apply()
    expect(api.patchBodies).toHaveLength(0)
    const picker = view.getByRole('combobox', { name: nameOf(endpoint) }) as HTMLSelectElement
    const inherited = () => (view.getByLabelText(nameOf(network)) as HTMLSelectElement).selectedOptions[0]?.textContent
    expect(picker.value).toBe('former')
    expect(inherited()).toContain('연결 종류 미확인')
    expect(view.getByRole('option', { name: 'builder · Firecracker VM' })).toBeTruthy()
    fireEvent.change(picker, { target: { value: 'builder' } })
    expect(inherited()).toBe('VM 인터넷 설정을 따름')
    apply()
    await waitFor(() => expect(api.patchBodies[0]?.changes).toMatchObject([
      { op: 'set_string', full_key: profile.full_key, value: 'remote_ssh' },
      { op: 'set_string', full_key: endpoint.full_key, value: 'builder' },
    ]))
  })

  it('allows clearing a required sandbox value only when the resulting profile no longer needs it', async () => {
    const profile = { ...keeperField('sandbox_profile', 'enum', 'docker'), enum_values: ['docker', 'microvm', 'remote_ssh'] }
    const image = keeperField('sandbox_image', 'string', 'base')
    const endpoint = keeperField('remote_endpoint', 'string', null)
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('sandbox_infra', [profile, image, endpoint])],
    }) })
    const { view, apply } = renderAlpha()
    fireEvent.input(await view.findByLabelText(nameOf(image)), { target: { value: '' } })
    apply()
    expect(api.patchBodies).toHaveLength(0)
    fireEvent.change(view.getByLabelText(nameOf(profile)), { target: { value: 'remote_ssh' } })
    apply()
    expect(api.patchBodies).toHaveLength(0)
    fireEvent.input(view.getByLabelText(nameOf(endpoint)), { target: { value: 'work' } })
    apply()
    await waitFor(() => expect(api.patchBodies[0]?.changes).toEqual([
      { op: 'set_string', table: profile.table, key: profile.key, full_key: profile.full_key, value: 'remote_ssh' },
      { op: 'remove', table: image.table, key: image.key, full_key: image.full_key },
      { op: 'set_string', table: endpoint.table, key: endpoint.key, full_key: endpoint.full_key, value: 'work' },
    ]))
  })

  it('offers the networks the chosen environment can give, and does not save one it cannot', async () => {
    const profile = { ...keeperField('sandbox_profile', 'enum', 'docker'), enum_values: ['docker', 'microvm', 'remote_ssh'] }
    const network = { ...keeperField('network_mode', 'enum', 'none'), policy_backends: ['firecracker', 'apple_container'], enum_values: ['none', 'inherit', 'policy'] }
    const endpoint = keeperField('remote_endpoint', 'string', 'work')
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('sandbox_infra', [profile, network, endpoint])],
    }) })
    const { view, apply } = renderAlpha()
    const select = () => view.getByLabelText(nameOf(network)) as HTMLSelectElement
    const offered = () => [...select().options].filter((option) => option.value !== '' && !option.disabled).map((option) => option.value)
    await waitFor(() => expect(offered()).toEqual(['none', 'inherit']))
    fireEvent.change(view.getByLabelText(nameOf(profile)), { target: { value: 'remote_ssh' } })
    expect(offered()).toEqual(['inherit'])
    // The choice made before stays in view until the person makes another.
    expect(select().value).toBe('none')
    apply()
    expect(api.patchBodies).toHaveLength(0)
    fireEvent.change(select(), { target: { value: 'inherit' } })
    expect(select().selectedOptions[0]?.textContent).toContain('연결 종류 미확인')
    apply()
    await waitFor(() => expect(api.patchBodies[0]?.changes).toHaveLength(2))
  })

  it('does not call the internet of an SSH machine or of an offline workspace unlimited', async () => {
    const profile = { ...keeperField('sandbox_profile', 'enum', 'docker'), enum_values: ['docker', 'remote_ssh'] }
    const network = { ...keeperField('network_mode', 'enum', 'inherit'), policy_backends: [], enum_values: ['none', 'inherit', 'policy'] }
    const endpoint = { ...keeperField('remote_endpoint', 'enum', 'office'), enum_values: ['office', 'builder'], workspace_pools: ['builder'] }
    stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('sandbox_infra', [profile, network, endpoint])],
    }) })
    const { view } = renderAlpha()
    const words = async () => {
      const select = await view.findByLabelText(nameOf(network)) as HTMLSelectElement
      return select.selectedOptions[0]?.textContent
    }
    const seen = [await words()]
    fireEvent.change(view.getByLabelText(nameOf(profile)), { target: { value: 'remote_ssh' } })
    seen.push(await words())
    fireEvent.change(view.getByLabelText(nameOf(endpoint)), { target: { value: 'builder' } })
    seen.push(await words())
    expect(seen).toEqual(['제한 없음', '기기의 인터넷 그대로', 'VM 인터넷 설정을 따름'])
  })

  it.each(['firecracker', 'apple_container'])('saves policy on %s and opens the separate allowed hosts editor', async runtime => {
    const profile = { ...keeperField('sandbox_profile', 'enum', 'microvm'), enum_values: ['microvm'] }
    const network = { ...keeperField('network_mode', 'enum', 'none'), policy_backends: ['firecracker', 'apple_container'], enum_values: ['none', 'inherit', 'policy'] }
    const microvm = { ...keeperField('microvm_backend', 'enum', runtime), enum_values: [runtime] }
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('sandbox_infra', [profile, network, microvm])],
    }) })
    const { view, apply } = renderAlpha()
    fireEvent.change(await view.findByLabelText(nameOf(network)), { target: { value: 'policy' } })
    await view.findByTestId('keeper-allowed-hosts')
    apply()
    await waitFor(() => expect(api.patchBodies[0]?.changes).toEqual([
      { op: 'set_string', table: network.table, key: network.key, full_key: network.full_key, value: 'policy' },
    ]))
  })

  it.each([{ proxies: [] }, { proxies: ['apple_container'] }])('hides policy for Firecracker when the server lists $proxies', async ({ proxies }) => {
    const profile = { ...keeperField('sandbox_profile', 'enum', 'microvm'), enum_values: ['microvm'] }
    const network = { ...keeperField('network_mode', 'enum', 'none'), policy_backends: proxies, enum_values: ['none', 'inherit', 'policy'] }
    const microvm = { ...keeperField('microvm_backend', 'enum', 'firecracker'), enum_values: ['firecracker'] }
    stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('sandbox_infra', [profile, network, microvm])],
    }) })
    const { view } = renderAlpha()
    const access = await view.findByLabelText(nameOf(network)) as HTMLSelectElement
    expect([...access.options].some(option => option.value === 'policy' && !option.disabled)).toBe(false)
  })

  it.each([null, 'apple_container'])('checks policy against host default %s when clearing Firecracker', async fallback => {
    const profile = { ...keeperField('sandbox_profile', 'enum', 'microvm'), enum_values: ['microvm'] }
    const network = { ...keeperField('network_mode', 'enum', 'policy'), policy_backends: ['firecracker', 'apple_container'], enum_values: ['none', 'inherit', 'policy'] }
    const microvm = {
      ...keeperField('microvm_backend', 'enum', 'firecracker'),
      default_value: fallback, enum_values: ['firecracker', 'apple_container'],
    }
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('sandbox_infra', [profile, network, microvm])],
    }) })
    const { view, apply } = renderAlpha()
    fireEvent.change(await view.findByLabelText(nameOf(microvm)), { target: { value: '' } })
    apply()
    if (fallback === null) {
      expect(api.patchBodies).toHaveLength(0)
      fireEvent.change(view.getByLabelText(nameOf(microvm)), { target: { value: 'apple_container' } })
      apply()
    }
    const key = { table: microvm.table, key: microvm.key, full_key: microvm.full_key }
    const expected = fallback === null
      ? { ...key, op: 'set_string', value: 'apple_container' }
      : { ...key, op: 'remove' }
    await waitFor(() => expect(api.patchBodies[0]?.changes).toEqual([expected]))
  })

  it.each([
    { runtime: 'nerdctl_kata', proxies: ['firecracker', 'apple_container'] },
    { runtime: 'apple_container', proxies: ['firecracker'] },
  ])('requires a compatible network when switching from Firecracker to $runtime without a proxy', async ({ runtime, proxies }) => {
    const profile = { ...keeperField('sandbox_profile', 'enum', 'microvm'), enum_values: ['docker', 'microvm', 'remote_ssh'] }
    const network = { ...keeperField('network_mode', 'enum', 'policy'), policy_backends: proxies, enum_values: ['none', 'inherit', 'policy'] }
    const microvm = { ...keeperField('microvm_backend', 'enum', 'firecracker'), enum_values: ['firecracker', runtime] }
    const image = keeperField('sandbox_image', 'string', 'base')
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('sandbox_infra', [profile, network, microvm, image])],
    }) })
    const { view, apply } = renderAlpha()
    fireEvent.change(await view.findByLabelText(nameOf(microvm)), { target: { value: runtime } })
    apply()
    expect(api.patchBodies).toHaveLength(0)
    fireEvent.change(view.getByLabelText(nameOf(network)), { target: { value: 'inherit' } })
    apply()
    await waitFor(() => expect(api.patchBodies[0]?.changes).toEqual(expect.arrayContaining([
      expect.objectContaining({ op: 'set_string', full_key: microvm.full_key, value: runtime }),
      expect.objectContaining({ op: 'set_string', full_key: network.full_key, value: 'inherit' }),
    ])))
  })

  it('saves another setting of a Keeper whose stored network does not go with its environment', async () => {
    const profile = { ...keeperField('sandbox_profile', 'enum', 'docker'), enum_values: ['docker', 'microvm', 'remote_ssh'] }
    const network = { ...keeperField('network_mode', 'enum', 'policy'), policy_backends: ['firecracker', 'apple_container'], enum_values: ['none', 'inherit', 'policy'] }
    const image = keeperField('sandbox_image', 'string', 'base')
    const api = stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('sandbox_infra', [profile, network, image])],
    }) })
    const { view, apply } = renderAlpha()
    fireEvent.input(await view.findByLabelText(nameOf(image)), { target: { value: 'other' } })
    apply()
    await waitFor(() => expect(api.patchBodies[0]?.changes).toEqual([expect.objectContaining({ full_key: image.full_key, value: 'other' })]))
  })
})

describe('KeeperConfigTab Diff preview', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-keeper-admin' })
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  // An operator previewed a context-size change, then picked a new runtime.
  // The preview kept showing the context diff alone, so the runtime change
  // looked unsaved although "설정 적용" sent it.
  it('drops a preview once a field is edited after it', async () => {
    const api = stubConfigApi()
    const tab = renderAlpha()

    fireEvent.input(await tab.contextInput(), { target: { value: '400000' } })
    tab.preview()
    await waitFor(() => expect(tab.diff()).toContain('+keeper.max_context_override = 400000'))

    tab.pickActivation('manual')
    expect(tab.diff()).toBeNull()
    expect(tab.view.queryByText('저장하면 바뀌는 것')).toBeNull()

    tab.preview()
    await waitFor(() => expect(tab.diff()).toContain('+keeper.activation_mode = manual'))
    expect(tab.diff()).toContain('+keeper.max_context_override = 400000')
    expect(api.patchBodies).toHaveLength(2)
  })

  it.each([false, true])('retires only a rejected preview for the old draft (late=%s)', async (late) => {
    const api = stubConfigApi({ holdPatchReply: late, patchStatus: () => 422 })
    const tab = renderAlpha()
    const input = await tab.contextInput()
    fireEvent.input(input, { target: { value: '4096' } })
    tab.preview()
    await waitFor(() => expect(api.patchBodies).toHaveLength(1))
    if (!late) expect(await tab.view.findByText('rejected preview')).toBeTruthy()
    input.focus()
    fireEvent.input(input, { target: { value: '8192' } })
    api.releasePatchReplies()
    await waitFor(() => expect(tab.view.getByRole('button', { name: '저장' }).matches(':disabled')).toBe(false))
    expect(tab.view.queryByText('rejected preview')).toBeNull()
    expect(document.activeElement).toBe(input)
  })

  it.each([409, 429, 503])('keeps conflict and service errors across draft edits (%s)', async (patchStatus) => {
    stubConfigApi({ patchStatus: () => patchStatus })
    const tab = renderAlpha()
    const input = await tab.contextInput()
    fireEvent.input(input, { target: { value: '4096' } })
    tab.preview()
    const error = await tab.view.findByText(patchStatus === 409 ? /그 사이 설정 파일이 바뀌었습니다/ : 'rejected preview')
    fireEvent.input(input, { target: { value: '8192' } })
    expect(error.isConnected).toBe(true)
  })

  it('returns keyboard focus to the answer unless the user has moved on during a preview', async () => {
    const api = stubConfigApi({ holdPatchReply: true })
    const tab = renderAlpha()
    const input = await tab.contextInput()
    fireEvent.input(input, { target: { value: '32768' } })
    const preview = tab.view.getByRole('button', { name: '바뀌는 것 보기' })
    for (const moved of [false, true]) {
      // The same button closes what the first round opened.
      if (moved) fireEvent.click(preview)
      preview.focus()
      tab.preview()
      await waitFor(() => expect(preview.matches(':disabled')).toBe(true))
      if (moved) input.focus()
      api.releasePatchReplies()
      await waitFor(() => expect(preview.matches(':disabled')).toBe(false))
      const answer = tab.view.getByRole('heading', { name: '저장하면 바뀌는 것' })
      expect(document.activeElement).toBe(moved ? input : answer)
    }
  })

  it('does not show a preview whose reply lands after a field was edited', async () => {
    const api = stubConfigApi({ holdPatchReply: true })
    const tab = renderAlpha()

    fireEvent.input(await tab.contextInput(), { target: { value: '400000' } })
    tab.preview()
    await waitFor(() => expect(api.patchBodies).toHaveLength(1))

    tab.pickActivation('manual')
    api.releasePatchReplies()
    // The buttons re-enable in the same render that stores the late reply.
    await waitFor(() =>
      expect((tab.view.getByRole('button', { name: '바뀌는 것 보기' }) as HTMLButtonElement).disabled).toBe(false))
    expect(tab.diff()).toBeNull()
  })

  it('keeps an applied result on screen while the next edit starts', async () => {
    stubConfigApi()
    const tab = renderAlpha()

    fireEvent.input(await tab.contextInput(), { target: { value: '400000' } })
    tab.apply()
    await waitFor(() => expect(tab.view.getByText('저장했습니다.')).toBeTruthy())

    tab.pickActivation('manual')
    expect(tab.view.getByText('저장했습니다.')).toBeTruthy()
    expect(tab.diff()).toContain('+keeper.max_context_override = 400000')
  })
})

describe('KeeperConfigTab edits that wait', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    resetRouterForTests('/keepers/alpha/config')
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-keeper-admin' })
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
    resetShellStateForTests()
    resetRouterForTests()
  })

  const asksBeforeClosing = () => !window.dispatchEvent(new Event('beforeunload', { cancelable: true }))
  const valueOf = (input: HTMLElement) => (input as HTMLInputElement).value

  it('keeps an edit while another tab is open and asks before the page closes, until the file says the same', async () => {
    stubConfigApi()
    const first = renderAlpha()
    fireEvent.input(await first.contextInput(), { target: { value: '8192' } })
    first.view.unmount()
    expect(asksBeforeClosing()).toBe(true)

    const input = await renderAlpha().contextInput()
    expect(valueOf(input)).toBe('8192')
    fireEvent.input(input, { target: { value: '400' } })
    expect(asksBeforeClosing()).toBe(false)
  })

  it('reads the file again without asking when it could not be read, and keeps the edit', async () => {
    let isDown = false
    stubConfigApi({ readSchema: () => isDown
      ? json({ error: { message: 'offline' } }, 503)
      : envelope(CONTEXT_AND_ACTIVATION_SCHEMA) })
    const first = renderAlpha()
    fireEvent.input(await first.contextInput(), { target: { value: '8192' } })
    first.view.unmount()

    isDown = true
    const { view, contextInput } = renderAlpha()
    await view.findByText(/offline/)
    isDown = false
    fireEvent.click(view.getByRole('button', { name: '설정 새로고침' }))
    expect(view.queryByRole('dialog')).toBeNull()
    expect(valueOf(await contextInput())).toBe('8192')
  })

  it('names what changed in the file under an edit, before a save writes over it', async () => {
    const contextSize = (value: number) => keeperField('max_context_override', 'integer', value)
    let stored = 400
    let patchStatus: number | undefined = 409
    const api = stubConfigApi({
      patchStatus: () => patchStatus,
      readSchema: () => envelope({
        ...CONTEXT_AND_ACTIVATION_SCHEMA,
        file_sha256: `sha-${stored}`,
        categories: [category('keepers_runtime', [contextSize(stored), keeperField('memory_limit', 'integer', 7)])],
      }),
    })
    const { view, contextInput, apply } = renderAlpha()
    fireEvent.input(await contextInput(), { target: { value: '8192' } })
    const named = () => within(view.getByRole('region', { name: '설정 저장' })).queryAllByRole('listitem')
      .some((notice) => notice.textContent?.includes(nameOf(contextSize(stored))))
    expect(named()).toBe(false)

    stored = 1000
    apply()
    const conflict = await waitFor(() => {
      const box = view.queryByTestId('settings-cas-conflict')
      expect(box).not.toBeNull()
      return box!
    })
    patchStatus = undefined
    fireEvent.click(within(conflict).getByRole('button'))
    await waitFor(() => expect(named()).toBe(true))
    expect(valueOf(await contextInput())).toBe('8192')
    expect(view.container.contains(document.activeElement)).toBe(true)

    apply()
    await waitFor(() => expect(api.patchBodies).toHaveLength(2))
    expect(api.patchBodies[1]).toMatchObject({
      expected_sha256: 'sha-1000', changes: [{ full_key: 'keeper.max_context_override', value: 8192 }],
    })
  })

  it('puts edits back after they were all dropped, until the next save', async () => {
    const api = stubConfigApi()
    const { view, contextInput, pickActivation, apply } = renderAlpha()
    const input = await contextInput()
    fireEvent.input(input, { target: { value: '8192' } })
    pickActivation('manual')
    const drop = view.getByRole('button', { name: '모두 취소' })
    drop.focus()
    fireEvent.click(drop)
    expect(valueOf(input)).toBe('400')
    expect(asksBeforeClosing()).toBe(false)

    // The same button puts them back, so a pressed one never leaves with the focus.
    expect(document.activeElement).toBe(drop)
    fireEvent.click(drop)
    expect(valueOf(input)).toBe('8192')

    fireEvent.click(drop)
    pickActivation('manual')
    apply()
    await waitFor(() => expect(api.patchBodies).toHaveLength(1))
    expect(api.patchBodies[0]!.changes).toHaveLength(1)
    await waitFor(() => expect(view.getByText('저장했습니다.')).toBeTruthy())
    expect(view.queryByRole('button', { name: '취소한 변경 되살리기' })).toBeNull()
  })

  it('puts back every edit that was dropped, not only the last', async () => {
    stubConfigApi()
    const { view, contextInput, pickActivation } = renderAlpha()
    const input = await contextInput()
    const dropAll = () => fireEvent.click(view.getByRole('button', { name: '모두 취소' }))
    fireEvent.input(input, { target: { value: '8192' } })
    dropAll()
    pickActivation('manual')
    dropAll()
    fireEvent.click(view.getByRole('button', { name: '취소한 변경 되살리기' }))
    expect(valueOf(input)).toBe('8192')
    expect(valueOf(view.getByLabelText('언제 일하나'))).toBe('manual')
  })

  it('does not put back an edit that the file says by now', async () => {
    let stored = 400
    stubConfigApi({ readSchema: () => envelope({
      ...CONTEXT_AND_ACTIVATION_SCHEMA,
      categories: [category('keepers_runtime', [keeperField('max_context_override', 'integer', stored)])],
    }) })
    const { view, contextInput } = renderAlpha()
    fireEvent.input(await contextInput(), { target: { value: '8192' } })
    fireEvent.click(view.getByRole('button', { name: '모두 취소' }))
    stored = 8192
    fireEvent.click(view.getByRole('button', { name: '설정 새로고침' }))
    await waitFor(async () => expect(valueOf(await contextInput())).toBe('8192'))
    fireEvent.click(view.getByRole('button', { name: '취소한 변경 되살리기' }))
    expect(asksBeforeClosing()).toBe(false)
  })

  it('takes the receipt of a save away once another save is sent', async () => {
    let patchStatus: number | undefined
    const api = stubConfigApi({ patchStatus: () => patchStatus })
    const { view, contextInput, apply } = renderAlpha()
    fireEvent.input(await contextInput(), { target: { value: '8192' } })
    apply()
    await view.findByTestId('settings-apply-receipt')
    // The file is read again before the next edit.
    await waitFor(async () => expect(valueOf(await contextInput())).toBe('400'))

    patchStatus = 503
    fireEvent.input(await contextInput(), { target: { value: '9000' } })
    apply()
    await waitFor(() => expect(api.patchBodies).toHaveLength(2))
    await waitFor(() => expect(view.queryByTestId('settings-apply-receipt')).toBeNull())
  })

  it.each([undefined, 503])('settles a save whose tab was left before the answer (status %s)', async (patchStatus) => {
    const api = stubConfigApi({ holdPatchReply: true, patchStatus: () => patchStatus })
    const { view, contextInput, apply } = renderAlpha()
    fireEvent.input(await contextInput(), { target: { value: '8192' } })
    apply()
    await waitFor(() => expect(api.patchBodies).toHaveLength(1))
    view.unmount()
    await act(async () => { api.releasePatchReplies() })

    const refused = patchStatus !== undefined
    await waitFor(() => expect(asksBeforeClosing()).toBe(refused))
    await waitFor(() => expect(shellToasts.value.filter(({ tone }) => tone === 'error')).toHaveLength(refused ? 1 : 0))
    expect(valueOf(await renderAlpha().contextInput())).toBe(refused ? '8192' : '400')
  })

  it.each([8192, null])('settles a save on settings that were opened again before its answer (the file then says %s)', async (written) => {
    let stored: number | null = 400
    const api = stubConfigApi({
      holdPatchReply: true,
      readSchema: () => stored === null ? json({ error: { message: 'offline' } }, 503) : envelope({
        ...CONTEXT_AND_ACTIVATION_SCHEMA,
        categories: [category('keepers_runtime', [keeperField('max_context_override', 'integer', stored)])],
      }),
    })
    const first = renderAlpha()
    // The file does not spell the number as it was typed.
    fireEvent.input(await first.contextInput(), { target: { value: '08192' } })
    first.apply()
    await waitFor(() => expect(api.patchBodies).toHaveLength(1))
    first.view.unmount()

    const { view, contextInput } = renderAlpha()
    await contextInput()
    stored = written
    await act(async () => { api.releasePatchReplies() })
    await waitFor(() => expect(asksBeforeClosing()).toBe(false))
    if (written === null) await view.findByText(/offline/)
    else expect(valueOf(await contextInput())).toBe(String(written))
  })

  it('tells in a toast that a save was refused while the connections are on screen', async () => {
    const api = stubConfigApi({ holdPatchReply: true, patchStatus: () => 503 })
    const { contextInput, apply } = renderAlpha()
    fireEvent.input(await contextInput(), { target: { value: '8192' } })
    apply()
    await waitFor(() => expect(api.patchBodies).toHaveLength(1))
    await act(async () => { navigate('/keepers/alpha/config?section=connections') })
    expect(shellToasts.value).toHaveLength(0)
    await act(async () => { api.releasePatchReplies() })
    await waitFor(() => expect(shellToasts.value.map(({ tone }) => tone)).toEqual(['error']))
  })

  it.each([
    ['transient unavailable session (same epoch)', () => {
      authSession.value = { kind: 'unavailable', reason: 'session read failed' }
    }, true],
    ['genuine permission loss (same epoch)', () => {
      authSession.value = makePlayerSession()
    }, false],
    ['epoch-bumped unavailable session', () => {
      bumpSessionEpoch()
      authSession.value = { kind: 'unavailable', reason: 'unsupported role' }
    }, false],
  ])('handles save-failed toast on %s', async (_label, transition, expectToast) => {
    const api = stubConfigApi({ holdPatchReply: true, patchStatus: () => 503 })
    const { contextInput, apply } = renderAlpha()
    fireEvent.input(await contextInput(), { target: { value: '8192' } })
    apply()
    await waitFor(() => expect(api.patchBodies).toHaveLength(1))
    await act(async () => {
      transition()
      api.releasePatchReplies()
    })
    if (expectToast) {
      await waitFor(() => {
        expect(shellToasts.value).toHaveLength(1)
        expect(shellToasts.value[0]?.tone).toBe('error')
        expect(shellToasts.value[0]?.message).toContain('alpha 설정을 저장하지 못했습니다')
      })
    } else {
      await new Promise((resolve) => setTimeout(resolve, 0))
      expect(shellToasts.value).toEqual([])
    }
  })

  it('leaves a default setting where it stands while the edit that waited for it is cleared', async () => {
    const field = { ...keeperField('max_context_override', 'integer', null), provenance: 'default', value_state: 'inherited' }
    stubConfigApi({ readSchema: () => envelope({ ...CONTEXT_AND_ACTIVATION_SCHEMA, categories: [category('keepers_runtime', [field])] }) })
    const first = renderAlpha()
    fireEvent.click(await first.view.findByTestId('keeper-config-defaults-toggle'))
    fireEvent.input(await first.contextInput(), { target: { value: '8192' } })
    first.view.unmount()

    const input = await renderAlpha().contextInput()
    input.focus()
    fireEvent.input(input, { target: { value: '' } })
    expect(asksBeforeClosing()).toBe(false)
    expect(document.activeElement).toBe(input)
  })
})

describe('KeeperConfigTab model order', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resourceCache.clearAll()
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
  })

  it('has a card of its own and is no field of the TOML', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-keeper-admin' })
    stubConfigApi()
    const { view, contextInput } = renderAlpha()
    await contextInput()
    expect(view.getByTestId('keeper-order-card')).toBeTruthy()
    expect(view.queryByText('runtime.assignments.runtime')).toBeNull()
  })

  it('is left out for a session that may not change the Keeper', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    stubConfigApi()
    const { view } = renderAlpha()
    expect(await view.findByTestId('keeper-config-admin-locked')).toBeTruthy()
    expect(view.queryByTestId('keeper-order-card')).toBeNull()
  })
})

describe('KeeperConfigTab progressive disclosure and mode split', () => {
  beforeEach(() => {
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetRouterForTests('/keepers/alpha/config')
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-keeper-admin' })
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
    resetRouterForTests()
  })

  it('opens customized fields first, folds defaults, and hides zero-count category badges', async () => {
    const customField = { ...keeperField('max_context_override', 'integer', 8192), provenance: 'keeper', value_state: 'written_unlike_shipped', shipped_value: 4096 }
    const envField = { ...keeperField('api_endpoint', 'string', 'https://x.invalid'), provenance: 'env_override', value_state: 'inherited' }
    const inheritedField = { ...keeperField('timeout_s', 'integer', 30), provenance: 'default', value_state: 'inherited' }
    const asShippedField = { ...keeperField('retry_count', 'integer', 2), provenance: 'project', value_state: 'written_as_shipped' }
    const optionalField = { ...keeperField('notes', 'string', null), provenance: 'default', value_state: 'optional_unset' }
    const untouchedCatField = { ...keeperField('voice_always_allow', 'boolean', false), provenance: 'default', value_state: 'inherited' }

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/config/schema')) {
        return envelope({
          ...CONTEXT_AND_ACTIVATION_SCHEMA,
          categories: [
            category('config', [customField, envField, inheritedField, asShippedField, optionalField]),
            category('voice', [untouchedCatField]),
          ],
        })
      }
      if (isScheduledAutomationPageRead(url)) return json({ data: gqlScheduledAutomationPageData([]) })
      return json({ keeper: 'alpha', providers: [] })
    }))

    const view = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="alpha" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    expect(await view.findByLabelText(nameOf(customField))).toBeTruthy()
    expect(view.getByLabelText(nameOf(envField))).toBeTruthy()

    // Untouched defaults and optional_unset stay folded.
    expect(view.queryByLabelText(nameOf(inheritedField))).toBeNull()
    expect(view.queryByLabelText(nameOf(asShippedField))).toBeNull()
    expect(view.queryByLabelText(nameOf(optionalField))).toBeNull()

    // Default runtime mode hides connections/secrets cards.
    expect(view.queryByRole('region', { name: '서비스 로그인' })).toBeNull()
    expect(view.queryByRole('region', { name: 'Keeper 시크릿 환경변수' })).toBeNull()

    // Expanding reveals folded default fields cleanly.
    fireEvent.click(view.getAllByTestId('keeper-config-defaults-toggle')[0]!)
    expect(view.getByLabelText(nameOf(inheritedField))).toBeTruthy()
    expect(view.getByLabelText(nameOf(asShippedField))).toBeTruthy()
    expect(view.getByLabelText(nameOf(optionalField))).toBeTruthy()

    // Each group folds its own.
    expect(view.queryByLabelText(nameOf(untouchedCatField))).toBeNull()
  })

  it('draws the settings again when the address drops ?section=services', async () => {
    resetRouterForTests('/keepers/alpha/config?section=services')
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/config/schema')) return envelope(CONTEXT_AND_ACTIVATION_SCHEMA)
      if (isScheduledAutomationPageRead(url)) return json({ data: gqlScheduledAutomationPageData([]) })
      return json({ keeper: 'alpha', providers: [] })
    }))

    const view = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="alpha" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    expect(await view.findByRole('region', { name: '서비스 로그인' })).toBeTruthy()

    const { navigate } = await import('../../routes/router')
    await act(async () => {
      navigate('/keepers/alpha/config')
    })
    expect(await view.findByRole('region', { name: '지시문 · 동작' })).toBeTruthy()
    expect(view.queryByRole('region', { name: '서비스 로그인' })).toBeNull()
  })
})
