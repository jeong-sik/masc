// @vitest-environment jsdom

import { graphqlOperation } from '../../test-support/graphql-request'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { runtimeTomlSourceGeneration } from '../../lib/runtime-toml-source-generation'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import { renderInShell } from '../../test-support/relay-shell'
import { jobWords } from '../models/words'
import { PresetsTab } from './presets-tab'
import { PromptsTab } from './prompts-tab'
import type { PresetShow } from './presets-wire'
import { committedRuntime, listing, manifest, restored, show } from './presets-wire.test-fixture'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

const jobName = (id: string) => resolveCopy(jobWords(id).name)

async function flushUi(ms = 25): Promise<void> {
  await new Promise(resolve => setTimeout(resolve, ms))
}

function prompt(key: string, effective: string, source: 'FILE' | 'OVERRIDE' = 'FILE') {
  const revision = `${source} ${effective}`
  return {
    id: `prompt:${key}`,
    key,
    category: 'keeper',
    operatorSurface: 'PRIMARY',
    authoringIssues: [],
    description: `${key} 설명`,
    effective,
    source,
    fileValue: effective,
    filePath: '/workspace/.masc/config/prompts/keeper.md',
    override: source === 'OVERRIDE'
      ? { id: `text:${key}`, key, value: effective, heldBackReason: null, defaultMoved: false, revision }
      : null,
    revision,
    templateVariables: [],
  }
}

const CATALOG = {
  prompts: [
    prompt('keeper.worldview', '<world>\n</world>'),
    prompt('judge.board', 'judge the board.', 'OVERRIDE'),
  ],
  heldBack: [],
}

function gqlPresetsListing(names: readonly string[], unreadable: readonly unknown[] = []) {
  const rest = listing(names, unreadable)
  return {
    presets: rest.presets.map(p => ({
      name: p.name,
      description: p.description,
      createdAt: p.created_at,
      overrideCount: p.override_count,
      overrideKeys: p.override_keys,
      keepers: p.keepers,
      assignmentCount: p.assignment_count,
      laneCount: p.lane_count,
    })),
    unreadable: rest.unreadable,
  }
}

function gqlPresetDetail(raw: ReturnType<typeof show>) {
  const rest = raw as unknown as PresetShow
  return {
    __typename: 'PresetDetailFound',
    directory: rest.directory,
    preset: {
      name: rest.preset.name,
      description: rest.preset.description,
      createdAt: rest.preset.created_at,
      promptOverrides: rest.preset.prompt_overrides.map(o => ({
        key: o.key,
        value: o.value,
        bytes: o.bytes,
        templateVariables: o.template_variables,
      })),
      instructions: rest.preset.instructions.map(i => ({
        keeperFile: i.keeper_file,
        bytes: i.bytes,
        text: i.text,
      })),
      assignments: rest.preset.assignments,
      lanes: rest.preset.lanes.map(l => ({
        laneId: l.job,
        enabled: l.enabled,
        steps: l.steps?.map(step => ({
          service: step.service,
          model: step.model,
          effort: step.effort ?? null,
          thinking: step.thinking ?? null,
          ownAccounts: step.accounts ?? null,
          request: Object.entries(step.request ?? {}).map(([key, value]) => ({ key, valueJson: JSON.stringify(value) })),
        })) ?? null,
        maxOutputTokens: l.max_output_tokens,
      })),
    },
    savedSettings: rest.saved_settings.status === 'unavailable'
      ? { status: 'UNAVAILABLE', reason: rest.saved_settings.reason }
      : { status: rest.saved_settings.status.toUpperCase(), reason: null },
    jobsBackToDefault: rest.jobs_back_to_default?.map(({ job, on_now, on_after, lacks }) => ({ job, onNow: on_now, onAfter: on_after, lacks })) ?? null,
    defaultPrompts: rest.default_prompts.status === 'differs'
      ? {
          status: 'DIFFERS',
          changes: rest.default_prompts.changes.map(c => ({
            key: c.key,
            savedSha256: c.saved_sha256,
            currentSha256: c.current_sha256,
          })),
        }
      : { status: rest.default_prompts.status.toUpperCase(), changes: [] },
  }
}

interface Post { readonly url: string; readonly body: unknown }

interface Serve {
  readonly answer: (url: string, body: unknown) => Response | Promise<Response>
  /** The shared prompts; `null` when they cannot be read. */
  readonly catalog?: unknown
  readonly unreadable?: readonly unknown[]
  readonly showOf?: (name: string) => Response | Promise<Response>
}

function serve(options: Serve | Serve['answer']) {
  const {
    answer,
    catalog = CATALOG,
    unreadable = [],
    showOf = (name: string) => jsonResponse({ data: { preset: gqlPresetDetail(show(name)) } }),
  } = typeof options === 'function' ? { answer: options } : options
  const posts: Post[] = []
  const reads: string[] = []
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (init?.method === 'POST') {
      const body: unknown = JSON.parse(String(init.body))
      posts.push({ url, body })
      return answer(url, body)
    }
    const op = graphqlOperation(url, init)
    if (op === 'PromptsTabCatalogQuery') {
      reads.push(op)
      return catalog === null ? jsonResponse({}, 500) : jsonResponse({ data: { prompts: catalog } })
    }
    if (op === 'PresetsPanelListingQuery') {
      reads.push('/api/v1/presets')
      return jsonResponse({ data: { presets: gqlPresetsListing(['default', '_autosave', 'night'], unreadable) } })
    }
    if (op === 'PresetDetailQuery') {
      const vars = JSON.parse(new URL(url, 'http://localhost').searchParams.get('variables') ?? '{}') as { name?: string }
      const name = vars.name ?? ''
      reads.push(`/api/v1/presets/show?name=${encodeURIComponent(name)}`)
      return showOf(name)
    }
    reads.push(url)
    return jsonResponse({})
  }) as typeof fetch
  return { posts, reads: (url: string) => reads.filter(r => r === url).length }
}

/** Over `serve`: once a write was sent, every read of `url` fails with no answer. A read by operation is named by it. */
function failReadsAfterWrite(url: string) {
  const served = globalThis.fetch
  let wrote = false
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (init?.method === 'POST') wrote = true
    const raw = String(input)
    const op = graphqlOperation(raw)
    const presetShowName = op === 'PresetDetailQuery'
      ? (JSON.parse(new URL(raw, 'http://localhost').searchParams.get('variables') ?? '{}') as { name?: string }).name
      : undefined
    const matches =
      raw === url
      || url === op
      || (url === '/api/v1/presets' && op === 'PresetsPanelListingQuery')
      || (presetShowName !== undefined && url === `/api/v1/presets/show?name=${encodeURIComponent(presetShowName)}`)
    if (wrote && matches) throw new TypeError('Failed to fetch')
    return served(input, init)
  }) as typeof fetch
}

const SHOW_DEFAULT = '/api/v1/presets/show?name=default'

describe('Settings → presets', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resourceCache.clearAll()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    bumpSessionEpoch()
    resetShellStateForTests()
    container.remove()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  const click = (selector: string) => {
    const el = container.querySelector<HTMLButtonElement>(selector)
    expect(el).not.toBeNull()
    el!.click()
  }
  const pick = async (name: string) => {
    const row = await vi.waitFor(() => {
      const found = Array.from(container.querySelectorAll<HTMLButtonElement>('[role="listitem"] button'))
        .find(b => b.dataset.promptKey === name || b.querySelector('.mono')?.textContent === name)
      expect(found).toBeDefined()
      return found!
    })
    row.click()
    await flushUi()
  }
  const openPresets = () => { renderInShell(html`<${PresetsTab} title="프리셋" />`, { container }) }
  const openPrompts = () => { renderInShell(html`<${PromptsTab} title="공유 프롬프트" />`, { container }) }
  const open = async (name: string) => {
    openPresets()
    await pick(name)
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-override"]')).not.toBeNull())
  }
  const text = () => container.textContent ?? ''
  const typeInto = async (label: string, text: string) => {
    const input = container.querySelector<HTMLInputElement>(`input[aria-label="${label}"]`)!
    input.value = text
    input.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()
  }

  it('compares the preset with the text in force and names the overrides a restore clears', async () => {
    serve({
      answer: () => jsonResponse({}),
      catalog: { ...CATALOG, prompts: [prompt('keeper.worldview', '<world>\n</world>', 'OVERRIDE'), prompt('judge.board', 'judge the board.', 'OVERRIDE')] },
    })
    await open('default')
    expect(container.querySelector('[data-testid="preset-override"] summary')?.textContent).toContain('지금과 다름')
    expect(container.querySelector('[data-testid="preset-override-diff"]')).not.toBeNull()
    const clears = container.querySelector('[data-testid="preset-clears"]')?.textContent ?? ''
    expect(clears).toContain('judge.board')
    expect(clears).not.toContain('keeper.worldview')
    expect(text()).toContain('지금 설정과 다름')
    expect(Array.from(container.querySelectorAll('[data-testid="preset-job"] li'), step => step.textContent)).toEqual([
      'claude-opus-5-6 high · claude-code · 계정 second',
      'glm-5.3-flash 사고 끔 · zai · temperature 0.2',
    ])
    expect(text()).toContain('기본 순서를 따릅니다')
  })

  it('keeps the row of a Keeper the reader may not read, without its instructions', async () => {
    const detail = gqlPresetDetail(show('default'))
    const instructions = [
      { keeperFile: 'code-reviewer', bytes: 12, text: 'review code.' },
      { keeperFile: 'muse', bytes: 11, text: null },
    ]
    serve({
      answer: () => jsonResponse({}),
      showOf: () => jsonResponse({ data: { preset: { ...detail, preset: { ...detail.preset, instructions } } } }),
    })
    await open('default')
    const wordsOf = (keeper: string) => Array.from(container.querySelectorAll('details'))
      .find(row => row.querySelector('summary')?.textContent?.includes(keeper))
      ?.querySelector('pre')
    expect(wordsOf('code-reviewer')?.textContent).toBe('review code.')
    // Undefined would mean that the row is missing.
    expect(wordsOf('muse')).toBeNull()
  })

  it('says why when the preset on the list is absent or cannot be read', async () => {
    serve({
      answer: () => jsonResponse({}),
      showOf: (name) => name === 'night'
        ? jsonResponse({ data: { preset: { __typename: 'PresetDetailUnavailable', name, reason: 'manifest names night, directory is default' } } })
        : jsonResponse({ data: { preset: { __typename: 'PresetDetailNotFound', name } } }),
    })
    openPresets()
    await pick('default')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-absent"]')).not.toBeNull())
    await pick('night')
    await vi.waitFor(() => expect(container.textContent).toContain('manifest names night, directory is default'))
  })

  it('creates a preset, and replaces one only after the operator says so', async () => {
    const server = serve((url) => url === '/api/v1/presets/create'
      ? jsonResponse({ ok: false, error: 'preset default already exists' }, 409)
      : jsonResponse({ ok: true, preset: manifest('default') }))
    await open('default')
    await typeInto('새 프리셋 이름', 'a b')
    expect(container.querySelector<HTMLButtonElement>('[data-testid="preset-save"]')?.disabled).toBe(true)
    await typeInto('새 프리셋 이름', 'default')
    await typeInto('새 프리셋 설명', 'night shift')
    click('[data-testid="preset-save"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-taken"]')).not.toBeNull())
    expect(server.posts).toEqual([{ url: '/api/v1/presets/create', body: { name: 'default', description: 'night shift' } }])
    const showReads = server.reads(SHOW_DEFAULT)
    click('[data-testid="preset-replace"]')
    await vi.waitFor(() => expect(server.posts).toHaveLength(2))
    expect(server.posts[1]).toEqual({ url: '/api/v1/presets', body: { name: 'default', description: 'night shift' } })
    await vi.waitFor(() => expect(server.reads(SHOW_DEFAULT)).toBeGreaterThan(showReads))
  })

  it('keeps a taken name to replace after leaving the page before the 409 arrives', async () => {
    let release: (r: Response) => void = () => {}
    const server = serve((url) => url === '/api/v1/presets/create'
      ? new Promise<Response>(resolve => { release = resolve })
      : jsonResponse({ ok: true, preset: manifest('default') }))
    openPresets()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-save-form"]')).not.toBeNull())
    await typeInto('새 프리셋 이름', 'default')
    await typeInto('새 프리셋 설명', 'night shift')
    click('[data-testid="preset-save"]')
    await vi.waitFor(() => expect(server.posts).toHaveLength(1))
    openPrompts()
    await flushUi()
    release(jsonResponse({ ok: false, error: 'preset default already exists' }, 409))
    await vi.waitFor(() => expect(shellToasts.value.at(-1)?.tone).toBe('warning'))
    expect(shellToasts.value.at(-1)?.message).toContain('default')
    expect(container.querySelector('[data-testid="preset-write-pending"]')).toBeNull()
    openPresets()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-taken"]')?.textContent).toContain('default'))
    click('[data-testid="preset-replace"]')
    await vi.waitFor(() => expect(server.posts).toHaveLength(2))
    expect(server.posts[1]).toEqual({ url: '/api/v1/presets', body: { name: 'default', description: 'night shift' } })
  })

  it('closes the replace offer when the description changes after a 409', async () => {
    const server = serve(() => jsonResponse({ ok: false, error: 'preset default already exists' }, 409))
    openPresets()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-save-form"]')).not.toBeNull())
    await typeInto('새 프리셋 이름', 'default')
    await typeInto('새 프리셋 설명', 'night shift')
    click('[data-testid="preset-save"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-taken"]')).not.toBeNull())
    await typeInto('새 프리셋 설명', 'EDITED AFTER 409')
    expect(container.querySelector('[data-testid="preset-taken"]')).toBeNull()
    expect(server.posts).toHaveLength(1)
  })

  it('tells the operator, without naming the preset, that a session change lost the answer of a write in flight', async () => {
    serve(() => new Promise<Response>(() => {}))
    await open('default')
    click('[data-testid="preset-restore"]')
    await flushUi()
    click('[data-testid="preset-restore-go"]')
    await flushUi()
    bumpSessionEpoch()
    await vi.waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain('세션이 바뀌어서'))
    expect(shellToasts.value.at(-1)?.tone).toBe('warning')
    expect(shellToasts.value.at(-1)?.message).not.toContain('default')
  })

  it('closes a refusal, and drops the last restore report when a new write starts', async () => {
    serve((url) => url === '/api/v1/presets/restore'
      ? jsonResponse(restored('default'))
      : jsonResponse({ ok: false, error: 'preset default not found' }, 404))
    await open('default')
    click('[data-testid="preset-restore"]')
    await flushUi()
    click('[data-testid="preset-restore-go"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-restore-report"]')).not.toBeNull())
    click('[data-testid="preset-delete"]')
    await flushUi()
    click('[data-testid="preset-delete-go"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-refusal"]')?.textContent).toContain('preset default not found'))
    expect(container.querySelector('[data-testid="preset-restore-report"]')).toBeNull()
    click('[data-testid="preset-refusal-dismiss"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-refusal"]')).toBeNull())
  })

  it('reads the preset picked after returning to the page when an earlier write answers', async () => {
    let release: (r: Response) => void = () => {}
    const server = serve(() => new Promise<Response>(resolve => { release = resolve }))
    await open('default')
    click('[data-testid="preset-restore"]')
    await flushUi()
    click('[data-testid="preset-restore-go"]')
    await flushUi()
    openPrompts()
    await flushUi()
    openPresets()
    await pick('night')
    // The detail's own first read runs after paint; count from after it.
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-override"]')).not.toBeNull())
    await flushUi(150)
    const nightReads = server.reads('/api/v1/presets/show?name=night')
    release(jsonResponse(restored('default')))
    await vi.waitFor(() => expect(server.reads('/api/v1/presets/show?name=night')).toBeGreaterThan(nightReads))
  })

  it('says it cannot tell what a restore clears while the prompt catalog is unread', async () => {
    serve({ answer: () => jsonResponse({}), catalog: null })
    await open('default')
    expect(container.querySelector('[data-testid="preset-clears-unknown"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="preset-clears"]')).toBeNull()
  })

  it('reads the list, the preset on screen and the prompt catalog again on refresh, and the preset when its row is clicked again', async () => {
    const server = serve(() => jsonResponse({}))
    await open('default')
    const before = [server.reads('/api/v1/presets'), server.reads(SHOW_DEFAULT), server.reads('PromptsTabCatalogQuery')]
    const refresh = Array.from(container.querySelectorAll<HTMLButtonElement>('.refresh-btn'))
      .find(b => b.closest('.wka-card')?.querySelector('[aria-label="프리셋 목록"]') != null)
    expect(refresh).toBeDefined()
    refresh!.click()
    await vi.waitFor(() => expect([server.reads('/api/v1/presets'), server.reads(SHOW_DEFAULT), server.reads('PromptsTabCatalogQuery')]
      .every((n, i) => n > before[i]!)).toBe(true))
    const showReads = server.reads(SHOW_DEFAULT)
    await pick('default')
    await vi.waitFor(() => expect(server.reads(SHOW_DEFAULT)).toBeGreaterThan(showReads))
  })

  it('names the drafts of shared prompts the restore leaves, in its confirm', async () => {
    serve(() => jsonResponse({}))
    openPrompts()
    await pick('keeper.worldview')
    const area = container.querySelector<HTMLTextAreaElement>('textarea')!
    area.value = '<world>unsaved</world>'
    area.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()
    openPresets()
    await pick('default')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-restore"]')?.hasAttribute('disabled')).toBe(false))
    click('[data-testid="preset-restore"]')
    await flushUi()
    expect(container.querySelector('[data-testid="preset-restore-drafts"]')?.textContent).toContain('keeper.worldview')
  })

  it.each([{ ok: true }, { ok: true, preset: manifest('other') }])(
    'keeps the draft and refreshes without replay for an unconfirmed save %j', async answer => {
      const server = serve(() => jsonResponse(answer))
      openPresets()
      await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-save-form"]')).not.toBeNull())
      await typeInto('새 프리셋 이름', 'night')
      await typeInto('새 프리셋 설명', 'keep me')
      const listingReads = server.reads('/api/v1/presets')
      click('[data-testid="preset-save"]')
      await vi.waitFor(() => expect(server.reads('/api/v1/presets')).toBeGreaterThan(listingReads))
      await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-refusal"]')).not.toBeNull())
      expect(server.posts).toHaveLength(1)
      expect(container.querySelector<HTMLInputElement>('input[aria-label="새 프리셋 이름"]')?.value).toBe('night')
      expect(container.querySelector<HTMLInputElement>('input[aria-label="새 프리셋 설명"]')?.value).toBe('keep me')
      expect(shellToasts.value.at(-1)?.tone).toBe('warning')
    },
  )

  it('rejects a completed restore for a different preset without replay', async () => {
    const server = serve(() => jsonResponse(restored('other', committedRuntime)))
    await open('default')
    click('[data-testid="preset-restore"]')
    await flushUi()
    click('[data-testid="preset-restore-go"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-refusal"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="preset-restore-report"]')).toBeNull()
    expect(container.querySelector('[data-testid="preset-refusal"]')?.textContent).toContain('_autosave')
    expect(server.posts).toHaveLength(1)
    expect(shellToasts.value.at(-1)?.tone).toBe('warning')
  })

  it('invalidates runtime editors after a preset commits runtime.toml', async () => {
    serve(() => jsonResponse(restored('default', committedRuntime)))
    const generation = runtimeTomlSourceGeneration.peek()
    await open('default')
    click('[data-testid="preset-restore"]')
    await flushUi()
    click('[data-testid="preset-restore-go"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-restore-report"]')).not.toBeNull())
    expect(runtimeTomlSourceGeneration.peek()).toBe(generation + 1)
  })

  it('says the outcome is unknown and reads the lists again when no answer came back', async () => {
    const server = serve(() => { throw new TypeError('Failed to fetch') })
    const generation = runtimeTomlSourceGeneration.peek()
    await open('default')
    click('[data-testid="preset-restore"]')
    await flushUi()
    const listingReads = server.reads('/api/v1/presets')
    click('[data-testid="preset-restore-go"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-refusal"]')?.textContent).toContain('결과를 알 수 없습니다'))
    expect(server.reads('/api/v1/presets')).toBeGreaterThan(listingReads)
    expect(runtimeTomlSourceGeneration.peek()).toBe(generation + 1)
    expect(container.querySelector('[data-testid="preset-refusal"]')?.textContent).toContain('목록을 다시 읽었습니다')
  })

  it('says the list could not be read either when the read after an unknown outcome fails', async () => {
    serve(() => { throw new TypeError('Failed to fetch') })
    failReadsAfterWrite('/api/v1/presets')
    await open('default')
    click('[data-testid="preset-restore"]')
    await flushUi()
    click('[data-testid="preset-restore-go"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-refusal"]')?.textContent).toContain('목록도 다시 읽지 못했습니다'))
    expect(shellToasts.value.at(-1)?.message).toContain('결과를 알 수 없습니다')
  })

  it('says in the success toast when the prompt catalog read after a restore fails', async () => {
    serve(() => jsonResponse(restored('default')))
    failReadsAfterWrite('PromptsTabCatalogQuery')
    await open('default')
    click('[data-testid="preset-restore"]')
    await flushUi()
    click('[data-testid="preset-restore-go"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-restore-report"]')).not.toBeNull())
    await vi.waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain('이전 상태는'))
    expect(shellToasts.value.at(-1)?.message).toContain('목록은 다시 읽지 못했습니다')
  })

  it('keeps the selection when another deletion comes back', async () => {
    const server = serve(() => jsonResponse({ ok: true, deleted: 'night' }))
    await open('default')
    click('[data-testid="preset-delete"]')
    await flushUi()
    click('[data-testid="preset-delete-go"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-refusal"]')).not.toBeNull())
    expect(container.querySelector('[data-preset-row="default"]')?.getAttribute('aria-current')).toBe('true')
    expect(shellToasts.value.at(-1)?.tone).toBe('warning')
    expect(server.posts).toHaveLength(1)
  })

  it('says in the success toast when the preset list read after a delete fails', async () => {
    serve(() => jsonResponse({ ok: true, deleted: 'default' }))
    failReadsAfterWrite('/api/v1/presets')
    await open('default')
    click('[data-testid="preset-delete"]')
    await flushUi()
    click('[data-testid="preset-delete-go"]')
    await vi.waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain('default 프리셋을 삭제했습니다'))
    expect(shellToasts.value.at(-1)?.message).toContain('목록은 다시 읽지 못했습니다')
  })

  it('restores only after the confirm, reports each surface and reads the prompts again', async () => {
    const server = serve(() => jsonResponse(restored('default')))
    const generation = runtimeTomlSourceGeneration.peek()
    await open('default')
    const openedReads = server.reads(SHOW_DEFAULT)
    click('[data-testid="preset-restore"]')
    await flushUi()
    expect(server.reads(SHOW_DEFAULT)).toBe(openedReads + 1)
    expect(container.querySelector('[data-testid="preset-restore-confirm"]')?.textContent).toContain('_autosave')
    const jobs = [...container.querySelectorAll('[data-testid="preset-jobs-back-to-default"] li')].map(li => li.textContent?.trim())
    expect(jobs).toEqual([
      `${jobName('hitl_auto_judge')}: 기본 순서를 따릅니다.`,
      `${jobName('candle_appraiser')}: 지금 꺼져 있고, 복원하면 다시 켜집니다.`,
      `${jobName('workspace_memory_reader')}: 복원하면 꺼집니다.`,
      `${jobName('librarian_memory')}: 출력 길이 한도가 없어 돌지 않습니다.`,
      `${jobName('verifier_exact')}: 기본 순서에 이 일을 할 수 있는 계정이 없어 돌지 않습니다.`,
    ])
    expect(server.posts).toEqual([])
    const catalogReads = server.reads('PromptsTabCatalogQuery')
    const showReads = server.reads(SHOW_DEFAULT)
    click('[data-testid="preset-restore-go"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-restore-report"]')).not.toBeNull())
    expect(server.posts).toEqual([{ url: '/api/v1/presets/restore', body: { name: 'default' } }])
    expect(runtimeTomlSourceGeneration.peek()).toBe(generation)
    const report = container.querySelector('[data-testid="preset-restore-report"]')!.textContent!
    expect(report).toContain('keeper TOML not found')
    expect(report).toContain('일부만 복원했습니다')
    expect(shellToasts.value.at(-1)?.tone).toBe('warning')
    await vi.waitFor(() => expect(server.reads('PromptsTabCatalogQuery')).toBe(catalogReads + 1))
    await vi.waitFor(() => expect(server.reads(SHOW_DEFAULT)).toBeGreaterThan(showReads))
    await pick('night')
    expect(container.querySelector('[data-testid="preset-restore-report"]')?.textContent).toContain('default')
    openPrompts()
    await flushUi()
    openPresets()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-restore-report"]')?.textContent).toContain('default'))
    click('[data-testid="preset-restore-report"] button')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-restore-report"]')).toBeNull())
  })

  it('takes no answer to the question before the preset is read again', async () => {
    let asked = false
    let answerRead = () => {}
    serve({
      answer: () => jsonResponse(restored('default')),
      showOf: (name) => {
        const shown = jsonResponse({ data: { preset: gqlPresetDetail(show(name)) } })
        return asked ? new Promise<Response>(resolve => { answerRead = () => resolve(shown) }) : shown
      },
    })
    await open('default')
    asked = true
    click('[data-testid="preset-restore"]')
    await flushUi()
    const go = () => container.querySelector<HTMLButtonElement>('[data-testid="preset-restore-go"]')
    expect(go()?.disabled).toBe(true)
    answerRead()
    await vi.waitFor(() => expect(go()?.disabled).toBe(false))
  })

  it('prevents another preset write after the selection or the page changes and shows why a restore was refused', async () => {
    let release: (r: Response) => void = () => {}
    const server = serve(() => new Promise<Response>(resolve => { release = resolve }))
    await open('default')
    click('[data-testid="preset-restore"]')
    await flushUi()
    click('[data-testid="preset-restore-go"]')
    await flushUi()
    await pick('night')
    await vi.waitFor(() => expect(container.querySelector<HTMLButtonElement>('[data-testid="preset-restore"]')?.disabled).toBe(true))
    click('[data-testid="preset-restore"]')
    expect(server.posts).toHaveLength(1)
    openPrompts()
    await flushUi()
    openPresets()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-write-pending"]')?.textContent).toContain('default'))
    release(jsonResponse({ error: 'no order is called "gone"', code: 'model_settings_refused', refusals: [] }, 422))
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-refusal"]')?.textContent).toContain('no order is called "gone"'))
    expect(shellToasts.value.at(-1)?.tone).toBe('error')
    expect(container.querySelector('[data-testid="preset-write-pending"]')).toBeNull()
  })

  it('shows a refused delete when the page is opened again', async () => {
    let release: (r: Response) => void = () => {}
    serve(() => new Promise<Response>(resolve => { release = resolve }))
    await open('default')
    click('[data-testid="preset-delete"]')
    await flushUi()
    click('[data-testid="preset-delete-go"]')
    await flushUi()
    openPrompts()
    await flushUi()
    release(jsonResponse({ ok: false, error: 'preset default not found' }, 404))
    await vi.waitFor(() => expect(shellToasts.value.at(-1)?.tone).toBe('error'))
    openPresets()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-refusal"]')?.textContent).toContain('preset default not found'))
  })

  it('deletes a readable-named unreadable preset once, and offers nothing for a name the server refuses', async () => {
    let release: (r: Response) => void = () => {}
    const server = serve({
      answer: () => new Promise<Response>(resolve => { release = resolve }),
      unreadable: [
        { name: 'broken', reason: 'manifest.json: invalid JSON' },
        { name: 'my preset', reason: 'invalid preset name' },
      ],
    })
    openPresets()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="preset-unreadable-delete"]')).toHaveLength(1))
    click('[data-testid="preset-unreadable-delete"]')
    await flushUi()
    click('[data-testid="preset-unreadable-delete-go"]')
    await flushUi()
    click('[data-testid="preset-unreadable-delete-go"]')
    await flushUi()
    release(jsonResponse({ ok: true, deleted: 'broken' }))
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-unreadable-delete-go"]')).toBeNull())
    expect(server.posts).toEqual([{ url: '/api/v1/presets/delete', body: { name: 'broken' } }])
  })

  it('deletes only after the confirm and shows a refusal', async () => {
    const server = serve(() => jsonResponse({ ok: false, error: 'preset default not found' }, 404))
    await open('default')
    click('[data-testid="preset-delete"]')
    await flushUi()
    expect(server.posts).toEqual([])
    click('[data-testid="preset-delete-go"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-refusal"]')?.textContent).toContain('preset default not found'))
    expect(server.posts).toEqual([{ url: '/api/v1/presets/delete', body: { name: 'default' } }])
  })

  it('offers no save, restore or delete to a worker session without the admin permission', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const server = serve(() => jsonResponse({}))
    await open('default')
    expect(container.querySelector('[data-testid="preset-save-form"]')).toBeNull()
    expect(container.querySelector('[data-testid="preset-restore"]')).toBeNull()
    expect(container.querySelector('[data-testid="preset-delete"]')).toBeNull()
    expect(server.posts).toEqual([])
  })

  it.each([
    ['player', () => makePlayerSession()],
    ['signed_out', () => makeSignedOutSession()],
  ] as const)('reads neither presets nor prompts for a %s session', async (_label, makeSession) => {
    authSession.value = makeSession()
    const fetchSpy = vi.fn(async () => jsonResponse({ error: 'not found' }, 404))
    globalThis.fetch = fetchSpy as typeof fetch
    openPresets()
    await flushUi(40)
    expect(container.querySelector('[data-testid="presets-mode-notice"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="preset-save-form"]')).toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('focuses the preset filter on /, narrows rows, clears and blurs on Escape, and ignores IME/modals', async () => {
    serve(() => jsonResponse({}))
    openPresets()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-preset-row]')).toHaveLength(3))
    const input = container.querySelector<HTMLInputElement>('[data-testid="preset-filter-input"]')!
    expect(input.getAttribute('data-shortcut-search')).toBe('true')
    expect(container.querySelector('[data-testid="preset-filter-count"]')?.textContent).toBe('전체 3')

    // IME composing / must not steal focus.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', keyCode: 229, bubbles: true }))
    expect(document.activeElement).not.toBe(input)

    // Open modal blocks / focus.
    const modal = document.createElement('div')
    modal.setAttribute('aria-modal', 'true')
    document.body.appendChild(modal)
    window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true }))
    expect(document.activeElement).not.toBe(input)
    modal.remove()

    // Unmodified / focuses the filter input.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true }))
    expect(document.activeElement).toBe(input)

    // Narrow to "night".
    input.value = 'night'
    input.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()
    expect(container.querySelectorAll('[data-preset-row]')).toHaveLength(1)
    expect(container.querySelector('[data-testid="preset-filter-count"]')?.textContent).toBe('1 / 3')

    // First Escape clears the query; second Escape blurs.
    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
    await flushUi()
    expect(input.value).toBe('')
    expect(container.querySelectorAll('[data-preset-row]')).toHaveLength(3)
    expect(document.activeElement).toBe(input)

    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
    await flushUi()
    expect(document.activeElement).not.toBe(input)
  })

  it('steps across saved presets with IME-safe KeyJ/KeyK and loads PresetDetail', async () => {
    const server = serve(() => jsonResponse({}))
    openPresets()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-preset-row]')).toHaveLength(3))

    const current = () => container.querySelector('[data-preset-row][aria-current="true"]')?.getAttribute('data-preset-row') ?? null

    // IME composing KeyJ is ignored.
    window.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j', isComposing: true, bubbles: true }))
    await flushUi()
    expect(current()).toBeNull()

    // Typing inside an input ignores KeyJ.
    const filter = container.querySelector<HTMLInputElement>('[data-testid="preset-filter-input"]')!
    filter.focus()
    filter.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j', bubbles: true }))
    await flushUi()
    expect(current()).toBeNull()
    filter.blur()

    // KeyJ moves default -> _autosave -> night (clamped at end).
    window.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j', bubbles: true }))
    await vi.waitFor(() => expect(current()).toBe('default'))
    await vi.waitFor(() => expect(server.reads(SHOW_DEFAULT)).toBeGreaterThanOrEqual(1))

    window.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'ㅓ', bubbles: true }))
    await vi.waitFor(() => expect(current()).toBe('_autosave'))

    window.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j', bubbles: true }))
    await vi.waitFor(() => expect(current()).toBe('night'))

    window.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j', bubbles: true }))
    await flushUi()
    expect(current()).toBe('night')

    // KeyK steps back night -> _autosave -> default.
    window.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyK', key: 'ㅏ', bubbles: true }))
    await vi.waitFor(() => expect(current()).toBe('_autosave'))

    window.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyK', key: 'k', bubbles: true }))
    await vi.waitFor(() => expect(current()).toBe('default'))

    // ArrowDown, End, ArrowUp, and Home navigate across visible presets.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(current()).toBe('_autosave'))

    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(current()).toBe('night'))

    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(current()).toBe('_autosave'))

    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(current()).toBe('default'))

    // Editable target and modified keys must not hijack ArrowDown/End.
    filter.focus()
    filter.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }))
    await flushUi()
    expect(current()).toBe('default')
    filter.blur()

    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', shiftKey: true, bubbles: true, cancelable: true }))
    await flushUi()
    expect(current()).toBe('default')
  })

  it('wires aria-invalid/aria-describedby on invalid preset name, scopes role="alert" off confirm/refusal buttons, and prevents repeated Enter on restore/delete', async () => {
    serve(() => jsonResponse({ ok: false, error: 'preset default not found' }, 404))
    await open('default')

    // Invalid preset name links aria-invalid + aria-describedby to the live error element.
    const nameInput = container.querySelector<HTMLInputElement>('input[aria-label="새 프리셋 이름"]')!
    expect(nameInput.getAttribute('aria-invalid')).toBeNull()
    expect(nameInput.getAttribute('aria-describedby')).toBeNull()

    await typeInto('새 프리셋 이름', 'bad name')
    expect(nameInput.getAttribute('aria-invalid')).toBe('true')
    const describedBy = nameInput.getAttribute('aria-describedby')
    expect(describedBy).toBeTruthy()
    const errorEl = document.getElementById(describedBy!)
    expect(errorEl).not.toBeNull()
    expect(errorEl?.getAttribute('role')).toBe('alert')
    expect(errorEl?.textContent).toContain('영문, 숫자, 점, 밑줄, 하이픈')

    await typeInto('새 프리셋 이름', 'valid-name')
    expect(nameInput.getAttribute('aria-invalid')).toBeNull()
    expect(nameInput.getAttribute('aria-describedby')).toBeNull()

    // Restore confirm scopes role="alert" to warning text only and prevents repeated Enter on preset-restore-go.
    click('[data-testid="preset-restore"]')
    await flushUi()
    const restoreConfirm = container.querySelector<HTMLElement>('[data-testid="preset-restore-confirm"]')!
    expect(restoreConfirm).not.toBeNull()
    expect(restoreConfirm.getAttribute('role')).toBeNull()
    expect(restoreConfirm.querySelector('[role="alert"]')?.textContent).toContain('_autosave')
    const restoreGo = restoreConfirm.querySelector<HTMLButtonElement>('[data-testid="preset-restore-go"]')!
    for (const btn of restoreConfirm.querySelectorAll('button')) {
      expect(btn.closest('[role="alert"]')).toBeNull()
    }
    const repeatedRestoreEnter = new KeyboardEvent('keydown', { key: 'Enter', repeat: true, bubbles: true, cancelable: true })
    restoreGo.dispatchEvent(repeatedRestoreEnter)
    expect(repeatedRestoreEnter.defaultPrevented).toBe(true)

    // Delete confirm scopes role="alert" to warning text only and prevents repeated Enter on preset-delete-go.
    click('[data-testid="preset-delete"]')
    await flushUi()
    const confirmBox = container.querySelector<HTMLElement>('[data-testid="preset-delete-confirm"]')!
    expect(confirmBox).not.toBeNull()
    expect(confirmBox.getAttribute('role')).toBeNull()
    expect(confirmBox.querySelector('[role="alert"]')?.textContent).toContain('default')
    const deleteGo = confirmBox.querySelector<HTMLButtonElement>('[data-testid="preset-delete-go"]')!
    expect(deleteGo.closest('[role="alert"]')).toBeNull()
    for (const btn of confirmBox.querySelectorAll('button')) {
      expect(btn.closest('[role="alert"]')).toBeNull()
    }
    const repeatedEnter = new KeyboardEvent('keydown', { key: 'Enter', repeat: true, bubbles: true, cancelable: true })
    deleteGo.dispatchEvent(repeatedEnter)
    expect(repeatedEnter.defaultPrevented).toBe(true)

    // Refusal banner scopes role="alert" to text only so dismiss button is outside [role="alert"].
    click('[data-testid="preset-delete-go"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="preset-refusal"]')).not.toBeNull())
    const refusalBox = container.querySelector<HTMLElement>('[data-testid="preset-refusal"]')!
    expect(refusalBox.getAttribute('role')).toBeNull()
    expect(refusalBox.querySelector('[role="alert"]')?.textContent).toContain('preset default not found')
    const dismissBtn = refusalBox.querySelector<HTMLButtonElement>('[data-testid="preset-refusal-dismiss"]')!
    expect(dismissBtn.closest('[role="alert"]')).toBeNull()
  })
})
