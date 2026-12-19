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
import { catalogRows } from './settings-catalog'

function jsonResponse(body: unknown): Response {
  return new Response(JSON.stringify(body), { status: 200, headers: { 'Content-Type': 'application/json' } })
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
    entity: { entity, title, sub_group: null },
    kind: { type: 'string' },
    current_value: valueState === 'optional_unset' ? null : 'x',
    default_value: null,
    provenance: valueState === 'inherited' ? 'default' : 'project',
    value_state: valueState,
    reload_scope: 'next_turn',
    secret: false,
    writable: true,
    description: '',
  }
}

const GLM = { kind: 'model', id: 'glm-5' } as const
const ZAI_GLM = { kind: 'binding', provider: 'zai', model: 'glm-5' } as const
const OR_GLM = { kind: 'binding', provider: 'openrouter', model: 'glm-5' } as const
const OLD = { kind: 'model', id: 'old-model' } as const

describe('catalogRows', () => {
  it('puts a model with every provider that serves it, its context and where routing uses it', () => {
    const fields = [
      field('models.glm-5.max_context', GLM, 'glm-5'),
      field('zai.glm-5.is-default', ZAI_GLM, 'Z.AI'),
      field('openrouter.glm-5.api-name', OR_GLM, 'OpenRouter', 'written_unlike_shipped'),
      field('models.old-model.max_context', OLD, 'old-model'),
      field('providers.zai.base-url', { kind: 'provider', id: 'zai' }, 'Z.AI'),
    ]
    const resolved = {
      default_runtime: { id: 'zai.glm-5' },
      runtimes: [
        { id: 'zai.glm-5', effective_max_context: 200_000, supports_image_input: true, supports_image_output: false },
        { id: 'openrouter.glm-5', effective_max_context: 128_000, supports_image_input: false, supports_image_output: false },
      ],
      lanes: [{ id: 'coding', runtime_ids: ['openrouter.glm-5'] }, { id: 'other', runtime_ids: ['x.y'] }],
    } as unknown as RuntimeResolvedPayload
    const { models, providers } = catalogRows(fields, resolved)
    const glm = models.find((row) => row.id === 'glm-5')!
    expect(glm.providers).toEqual(['OpenRouter', 'Z.AI'])
    expect(glm.context).toBe(200_000)
    expect(glm.imageInput).toBe(true)
    expect(glm.imageOutput).toBe(false)
    expect(glm.lanes).toBe(1)
    expect(glm.isDefault).toBe(true)
    expect(glm.changed).toBe(1)
    expect(glm.parts.map((part) => [part.label, part.fields.length])).toEqual([
      ['모델', 1], ['OpenRouter 연결', 1], ['Z.AI 연결', 1],
    ])
    // A changed row comes before an unchanged one.
    expect(models.map((row) => row.id)).toEqual(['glm-5', 'old-model'])
    const old = models.find((row) => row.id === 'old-model')!
    expect([old.context, old.lanes, old.isDefault]).toEqual([null, 0, false])
    expect(providers.map((row) => [row.id, row.title, row.models])).toEqual([['zai', 'Z.AI', 1]])
  })
})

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

  // Providers and models open as rows. Only models routing uses show first;
  // a row opens a drawer with that model's fields, an unset optional key
  // waits behind 「옵션 추가」, and Escape returns focus to the row.
  it('lists used models, opens one in a drawer and closes it back to its row', async () => {
    const wire = (spec: ConfigFieldSpec) => ({
      table: spec.table,
      key: spec.key,
      full_key: spec.full_key,
      type: 'string',
      current_value: spec.current_value,
      default_value: null,
      provenance: spec.provenance,
      value_state: spec.value_state,
      reload_scope: 'next_turn',
      secret: false,
      writable: true,
      description: '',
      label: spec.key,
      entity: spec.entity!.entity,
      entity_title: spec.entity!.title,
      sub_group: null,
    })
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
            categories: [{
              id: 'runtime_providers',
              title: 'Providers & Models',
              field_count: 4,
              fields: [
                wire(field('models.glm-5.max_context', GLM, 'glm-5')),
                wire(field('models.glm-5.temperature', GLM, 'glm-5', 'optional_unset')),
                wire(field('zai.glm-5.is-default', ZAI_GLM, 'Z.AI')),
                wire(field('models.old-model.max_context', OLD, 'old-model')),
              ],
            }],
          },
        })
      }
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          runtimes: [{ id: 'zai.glm-5', provider_id: 'zai', model: 'glm-5', effective_max_context: 200_000 }],
          lanes: [{ id: 'coding', declared: true, runtime_ids: ['zai.glm-5'] }],
        }))
      }
      return jsonResponse({})
    }) as typeof fetch

    function RoutedSettings() {
      return html`<${RoutedScreen} screen=${SettingsWorkspace} subroute=${currentRoute.value.subroute} onNavigate=${navigate} onInspect=${vi.fn()} />`
    }
    render(html`<${RoutedSettings} />`, { container })
    const row = await vi.waitFor(() => {
      const button = container.querySelector<HTMLButtonElement>('[data-catalog-key="model:glm-5"]')
      expect(button).not.toBeNull()
      return button!
    }, { timeout: 3000 })
    expect(row.textContent).toContain('Z.AI')
    expect(row.textContent).toContain('200.0k')
    expect(row.textContent).toContain('lane 1')
    // The unused model waits behind 「전체」.
    expect(container.querySelector('[data-catalog-key="model:old-model"]')).toBeNull()
    // Catalog fields draw no inline editor until a row opens.
    expect(container.querySelector('[data-field-key="models.glm-5.max_context"]')).toBeNull()

    fireEvent.click(row)
    const drawer = container.querySelector('[data-testid="settings-drawer"]')!
    expect(drawer.querySelector('h3')?.textContent).toBe('glm-5')
    expect(document.activeElement).toBe(drawer.querySelector('h3'))
    expect(drawer.querySelector('[data-field-key="models.glm-5.max_context"]')).not.toBeNull()
    expect(drawer.querySelector('[data-field-key="zai.glm-5.is-default"]')).not.toBeNull()
    expect(drawer.querySelector('[data-field-key="models.glm-5.temperature"]')).toBeNull()
    const option = [...drawer.querySelectorAll('button')].find((button) => button.textContent?.includes('temperature'))!
    fireEvent.click(option)
    expect(drawer.querySelector('[data-field-key="models.glm-5.temperature"]')).not.toBeNull()

    fireEvent.keyDown(drawer, { key: 'Escape' })
    expect(container.querySelector('[data-testid="settings-drawer"]')).toBeNull()
    expect(document.activeElement).toBe(container.querySelector('[data-catalog-key="model:glm-5"]'))

    fireEvent.click(container.querySelector('[data-testid="settings-catalog-all"]')!)
    expect(container.querySelector('[data-catalog-key="model:old-model"]')).not.toBeNull()
  })
})
