import { html } from '../../lib/html'
import { fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import type { ConfigFieldSpec, ConfigEntity } from '../../api/config-schema'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { currentRoute, navigate, resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests } from '../../shell/shell-state'
import { initUserPrefs, resetUserPrefs } from '../../lib/user-prefs'
import { isRuntimeResolvedGqlUrl, runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'
import type { RuntimeResolvedPayload } from '../runtime/types'
import { SettingsWorkspace } from './index'
import { catalogRows } from './settings-catalog-rows'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

function field(
  fullKey: string,
  entity: ConfigEntity,
  title: string,
  valueState: ConfigFieldSpec['value_state'] = 'inherited',
): ConfigFieldSpec {
  const dot = fullKey.lastIndexOf('.')
  return {
    table: fullKey.slice(0, dot),
    key: fullKey.slice(dot + 1),
    full_key: fullKey,
    env: null,
    entity: { entity, title },
    kind: { type: 'string' },
    current_value: valueState === 'optional_unset' ? null : 'x',
    default_value: null,
    provenance: valueState === 'inherited' ? 'default' : 'project',
    value_state: valueState,
    // A value written unlike the shipped file always carries the shipped one.
    shipped_value: valueState === 'written_unlike_shipped' ? 'shipped' : null,
    reload_scope: 'next_turn',
    secret: false,
    writable: true,
    description: '',
  }
}

const GLM = { kind: 'model', id: 'glm-5' } as const
const ZAI_GLM = { kind: 'binding', provider: 'zai', model: 'glm-5', model_table: 'glm-5' } as const
const OR_GLM = { kind: 'binding', provider: 'openrouter', model: 'glm-5', model_table: 'glm-5' } as const
const OLD = { kind: 'model', id: 'old-model' } as const

describe('catalogRows', () => {
  // `efforts = ["low", "high"]` makes runtimes zai.glm-5-low and
  // zai.glm-5-high. Both belong to glm-5 by the model table they come from.
  // codex serves glm-5 through a model set and writes no table for it.
  it('puts a model with every provider and effort runtime that serves it', () => {
    const fields = [
      field('models.glm-5.max_context', GLM, 'glm-5'),
      field('zai.glm-5.is-default', ZAI_GLM, 'Z.AI'),
      field('openrouter.glm-5.api-name', OR_GLM, 'OpenRouter', 'written_unlike_shipped'),
      field('models.old-model.max_context', OLD, 'old-model'),
      field('providers.zai.base-url', { kind: 'provider', id: 'zai' }, 'Z.AI'),
      field('providers.codex.model-set', { kind: 'provider', id: 'codex' }, 'Codex'),
    ]
    const runtime = (id: string, provider: string, context: number, imageInput: boolean) => ({
      id, provider_id: provider, provider, model_table_id: 'glm-5', effective_max_context: context,
      supports_image_input: imageInput, supports_image_output: false,
    })
    const resolved = {
      default_runtime: { id: 'zai.glm-5-high' },
      runtimes: [
        runtime('zai.glm-5-low', 'zai', 200_000, true),
        runtime('zai.glm-5-high', 'zai', 200_000, true),
        runtime('openrouter.glm-5', 'openrouter', 128_000, false),
        runtime('codex.glm-5', 'codex', 128_000, false),
      ],
      lanes: [{ id: 'coding', runtime_ids: ['zai.glm-5-low'] }, { id: 'other', runtime_ids: ['x.y'] }],
      exact_lanes: { state: 'read', lanes: [] },
    } as unknown as RuntimeResolvedPayload
    const { models, providers } = catalogRows(fields, resolved, new Set(['zai.glm-5.is-default']))
    const glm = models.find((row) => row.id === 'glm-5')!
    expect(glm.providers).toEqual(['OpenRouter', 'Z.AI', 'Codex'])
    expect(glm.context).toBe(200_000)
    expect([glm.imageInput, glm.imageOutput]).toEqual([true, false])
    expect(glm.usage).toEqual({ kind: 'known', lanes: 1, isDefault: true, media: false })
    expect([glm.changed, glm.staged]).toEqual([1, 1])
    expect(glm.parts.map((part) => [part.label, part.fields.length])).toEqual([
      ['모델', 1], ['OpenRouter 연결', 1], ['Z.AI 연결', 1],
    ])
    // A changed row comes before an unchanged one.
    expect(models.map((row) => row.id)).toEqual(['glm-5', 'old-model'])
    const old = models.find((row) => row.id === 'old-model')!
    expect([old.context, old.usage]).toEqual([null, { kind: 'known', lanes: 0, isDefault: false, media: false }])
    expect(providers.map((row) => [row.id, row.title, row.models])).toEqual([
      ['codex', 'Codex', { kind: 'known', count: 1 }],
      ['zai', 'Z.AI', { kind: 'known', count: 1 }],
    ])
  })

  // [zai.old] enabled = false declares a model Z.AI does not serve.
  it('leaves a turned-off binding table out of the provider count', () => {
    const off: ConfigFieldSpec = {
      ...field('zai.old.enabled', { kind: 'binding', provider: 'zai', model: 'old', model_table: 'old' }, 'Z.AI', 'written_unshipped'),
      kind: { type: 'boolean' },
      current_value: false,
    }
    const fields = [
      off,
      field('zai.glm-5.max-concurrent', ZAI_GLM, 'Z.AI'),
      field('providers.zai.base-url', { kind: 'provider', id: 'zai' }, 'Z.AI'),
    ]
    const resolved = { default_runtime: null, runtimes: [], lanes: [], exact_lanes: { state: 'read', lanes: [] } } as unknown as RuntimeResolvedPayload
    const { providers } = catalogRows(fields, resolved, new Set())
    expect(providers.find((row) => row.id === 'zai')!.models).toEqual({ kind: 'known', count: 1 })
  })

  // [zai.glm-5-low] names an id `efforts` expands from [models.glm-5]. The
  // runtime counts it under glm-5, so its fields stand there too.
  it('puts a binding table named after an expanded id under its model table', () => {
    const fields = [
      field('models.glm-5.max_context', GLM, 'glm-5'),
      field('zai.glm-5-low.max-concurrent', { kind: 'binding', provider: 'zai', model: 'glm-5-low', model_table: 'glm-5' }, 'Z.AI'),
      field('zai.ghost.max-concurrent', { kind: 'binding', provider: 'zai', model: 'ghost', model_table: null }, 'Z.AI'),
      field('providers.zai.base-url', { kind: 'provider', id: 'zai' }, 'Z.AI'),
    ]
    const resolved = {
      default_runtime: null,
      runtimes: [{ id: 'zai.glm-5-low', provider_id: 'zai', provider: 'zai', model_table_id: 'glm-5', effective_max_context: 1 }],
      lanes: [{ id: 'coding', runtime_ids: ['zai.glm-5-low'] }],
      exact_lanes: { state: 'read', lanes: [] },
    } as unknown as RuntimeResolvedPayload
    const { models, providers } = catalogRows(fields, resolved, new Set())
    expect(models.map((row) => row.id).sort()).toEqual(['ghost', 'glm-5'])
    const glm = models.find((row) => row.id === 'glm-5')!
    expect(glm.parts.map((part) => [part.label, part.fields.length])).toEqual([['모델', 1], ['Z.AI 연결 · glm-5-low', 1]])
    expect(glm.usage).toEqual({ kind: 'known', lanes: 1, isDefault: false, media: false })
    // ghost runs nothing but Z.AI declares it, so the row counts it.
    expect(providers.find((row) => row.id === 'zai')!.models).toEqual({ kind: 'known', count: 2 })
  })

  // An Exact lane or a media reader uses a model as much as a routing lane.
  it('counts a model an Exact lane or a media reader uses, and knows none without the Exact lanes', () => {
    const fields = [
      field('models.exact-only.max_context', { kind: 'model', id: 'exact-only' }, 'exact-only'),
      field('models.vision.max_context', { kind: 'model', id: 'vision' }, 'vision'),
    ]
    const runtime = (id: string, table: string) =>
      ({ id, provider_id: 'zai', provider: 'zai', model_table_id: table, effective_max_context: 1 })
    const read = {
      default_runtime: null,
      runtimes: [runtime('zai.exact-only', 'exact-only'), runtime('zai.vision', 'vision')],
      lanes: [],
      exact_lanes: { state: 'read', lanes: [{ id: 'librarian', runtime_ids: ['zai.exact-only'] }] },
      media: { vision_reader: 'zai.vision', image_generator: null },
    } as unknown as RuntimeResolvedPayload
    const usage = (payload: RuntimeResolvedPayload) =>
      Object.fromEntries(catalogRows(fields, payload, new Set()).models.map((row) => [row.id, row.usage]))
    expect(usage(read)).toEqual({
      'exact-only': { kind: 'known', lanes: 1, isDefault: false, media: false },
      vision: { kind: 'known', lanes: 0, isDefault: false, media: true },
    })
    const unread = { ...read, exact_lanes: { state: 'unavailable', reason: 'registry offline' } } as unknown as RuntimeResolvedPayload
    expect(usage(unread)).toEqual({ 'exact-only': { kind: 'unknown' }, vision: { kind: 'unknown' } })
  })

  it('does not call a model unused, or count a provider\'s models, without the runtime document', () => {
    const { models, providers } = catalogRows([
      field('models.glm-5.max_context', GLM, 'glm-5'),
      field('providers.zai.base-url', { kind: 'provider', id: 'zai' }, 'Z.AI'),
    ], null, new Set())
    expect(models[0]!.usage).toEqual({ kind: 'unknown' })
    expect(providers[0]!.models).toEqual({ kind: 'unknown' })
  })
})

const wire = (spec: ConfigFieldSpec) => ({
  table: spec.table,
  key: spec.key,
  full_key: spec.full_key,
  type: 'string',
  current_value: spec.current_value,
  default_value: null,
  provenance: spec.provenance,
  value_state: spec.value_state,
  shipped_value: spec.shipped_value,
  reload_scope: 'next_turn',
  secret: false,
  writable: true,
  description: '',
  label: spec.key,
  entity: spec.entity!.entity,
  entity_title: spec.entity!.title,
})

const FIELDS = [
  field('models.glm-5.max_context', GLM, 'glm-5'),
  field('models.glm-5.temperature', GLM, 'glm-5', 'optional_unset'),
  field('zai.glm-5.is-default', ZAI_GLM, 'Z.AI'),
  field('models.old-model.max_context', OLD, 'old-model'),
  field('models.edited.api-name', { kind: 'model', id: 'edited' }, 'edited', 'written_unlike_shipped'),
]

function mockFetch(resolved: 'read' | 'failed' | 'exact_unavailable') {
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    if (url.startsWith('/api/v1/config/schema')) {
      return jsonResponse({
        schema_version: 1,
        instance_id: 'inst-1',
        generated_at_unix: 1,
        data: {
          target: 'runtime',
          file_exists: true,
          file_sha256: 'sha256-1',
          categories: [{ id: 'runtime_providers', title: 'Providers & Models', field_count: FIELDS.length, fields: FIELDS.map(wire) }],
        },
      })
    }
    if (isRuntimeResolvedGqlUrl(url)) {
      if (resolved === 'failed') return jsonResponse({ error: 'runtime backend offline' }, 500)
      return jsonResponse(runtimeResolvedGqlBody({
        runtimes: [{ id: 'zai.glm-5-low', provider_id: 'zai', model: 'glm-5', model_table_id: 'glm-5', effective_max_context: 200_000 }],
        lanes: [{ id: 'coding', declared: true, runtime_ids: ['zai.glm-5-low'] }],
        exact_lanes: resolved === 'exact_unavailable'
          ? { state: 'unavailable', reason: 'registry offline' }
          : { state: 'read', lanes: [] },
      }))
    }
    return jsonResponse({})
  }) as typeof fetch
}

function RoutedSettings() {
  return html`<${RoutedScreen} screen=${SettingsWorkspace} subroute=${currentRoute.value.subroute} onNavigate=${navigate} onInspect=${vi.fn()} />`
}

describe('settings catalog page', () => {
  let container: HTMLDivElement
  let disposePrefs: () => void
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetRouterForTests('/settings?section=providers')
    resetShellStateForTests()
    resourceCache.clearAll()
    localStorage.clear()
    resetUserPrefs()
    disposePrefs = initUserPrefs()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    disposePrefs()
    render(null, { container })
    container.remove()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  const row = (key: string) => container.querySelector<HTMLButtonElement>(`[data-catalog-key="${key}"]`)
  const drawer = () => container.querySelector('[data-testid="settings-drawer"]')
  const waitRow = (key: string) => vi.waitFor(() => {
    const button = row(key)
    expect(button).not.toBeNull()
    return button!
  }, { timeout: 3000 })

  // Used and changed models show first; a row opens a drawer with that
  // model's fields, an unset optional key waits behind 「옵션 추가」, and
  // Escape returns focus to the row.
  it('lists used and changed models, opens one in a drawer and closes it back to its row', async () => {
    mockFetch('read')
    render(html`<${RoutedSettings} />`, { container })
    const glm = await vi.waitFor(() => {
      expect(row('model:glm-5')?.textContent).toContain('lane 1')
      return row('model:glm-5')!
    }, { timeout: 3000 })
    expect(glm.textContent).toContain('Z.AI')
    expect(glm.textContent).toContain('200.0k')
    expect(row('model:edited')?.textContent).toContain('기본값과 다름 1')
    // The unused, unchanged model waits behind 「전체」.
    expect(row('model:old-model')).toBeNull()
    // Catalog fields draw no inline editor until a row opens.
    expect(container.querySelector('[data-field-key="models.glm-5.max_context"]')).toBeNull()

    fireEvent.click(glm)
    const open = drawer()!
    expect(open.querySelector('h3')?.textContent).toBe('glm-5')
    expect(document.activeElement).toBe(open.querySelector('h3'))
    expect(open.querySelector('[data-field-key="zai.glm-5.is-default"]')).not.toBeNull()
    expect(open.querySelector('[data-field-key="models.glm-5.temperature"]')).toBeNull()
    const option = [...open.querySelectorAll('button')].find((button) => button.textContent?.includes('temperature'))!
    fireEvent.click(option)
    const revealed = open.querySelector('[data-field-key="models.glm-5.temperature"] input')
    expect(revealed).not.toBeNull()
    // The option button is gone; focus moves to the field it revealed.
    expect(document.activeElement).toBe(revealed)

    fireEvent.input(open.querySelector('[data-field-key="models.glm-5.max_context"] input')!, { target: { value: 'y' } })
    expect(row('model:glm-5')?.textContent).toContain('저장 전 1')

    fireEvent.keyDown(open, { key: 'Escape' })
    expect(drawer()).toBeNull()
    expect(document.activeElement).toBe(row('model:glm-5'))

    // The row toggles: pressed again, an open row closes its drawer.
    fireEvent.click(row('model:glm-5')!)
    expect(row('model:glm-5')?.getAttribute('aria-controls')).toBe(drawer()?.id)
    fireEvent.click(row('model:glm-5')!)
    expect(drawer()).toBeNull()
    expect(row('model:glm-5')?.getAttribute('aria-expanded')).toBe('false')
    expect(document.activeElement).toBe(row('model:glm-5'))

    fireEvent.click(container.querySelector('[data-testid="settings-catalog-all"]')!)
    expect(row('model:old-model')).not.toBeNull()
  })

  // Escape that ends an IME composition does not close the drawer.
  it('keeps the drawer open for an Escape that ends a composition', async () => {
    mockFetch('read')
    render(html`<${RoutedSettings} />`, { container })
    fireEvent.click(await waitRow('model:glm-5'))
    fireEvent.keyDown(drawer()!, { key: 'Escape', isComposing: true })
    expect(drawer()).not.toBeNull()
  })

  // A drawer drawn again after a search clears keeps focus in the search box.
  it('leaves focus in the search box when a search clears and the drawer returns', async () => {
    mockFetch('read')
    render(html`<${RoutedSettings} />`, { container })
    fireEvent.click(await waitRow('model:glm-5'))
    const search = container.querySelector<HTMLInputElement>('input[type="search"]')!
    search.focus()
    fireEvent.input(search, { target: { value: 'max_context' } })
    expect(drawer()).toBeNull()
    fireEvent.input(search, { target: { value: '' } })
    expect(drawer()).not.toBeNull()
    expect(document.activeElement).toBe(search)
  })

  // Without the runtime document no model is known to be unused.
  it('shows every model with a note when the runtime document fails', async () => {
    mockFetch('failed')
    render(html`<${RoutedSettings} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('쓰는 곳을 읽지 못해 모든 모델을 보여 줍니다')
    }, { timeout: 3000 })
    expect(row('model:old-model')).not.toBeNull()
    expect(container.querySelector('[data-testid="settings-catalog-used"]')).toBeNull()
  })

  it('shows every model with the reason when the Exact lanes are not read', async () => {
    mockFetch('exact_unavailable')
    render(html`<${RoutedSettings} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Exact lane 을 읽지 못해 모든 모델을 보여 줍니다: registry offline')
    }, { timeout: 3000 })
    expect(row('model:old-model')).not.toBeNull()
    expect(container.querySelector('[data-testid="settings-catalog-used"]')).toBeNull()
  })

  // The summary's change link opens the model's drawer and puts focus on
  // the changed field, not on the drawer's heading.
  it('opens a changed catalog field from the summary with focus on the field', async () => {
    mockFetch('read')
    resetRouterForTests('/settings')
    render(html`<${RoutedSettings} />`, { container })
    const link = await vi.waitFor(() => {
      const button = container.querySelector<HTMLButtonElement>('[data-change-key="models.edited.api-name"] button')
      expect(button).not.toBeNull()
      return button!
    }, { timeout: 3000 })
    fireEvent.click(link)
    await vi.waitFor(() => {
      expect(drawer()?.querySelector('h3')?.textContent).toBe('edited')
      expect(document.activeElement).toBe(container.querySelector('[data-field-key="models.edited.api-name"] input'))
    }, { timeout: 3000 })
  })
})
