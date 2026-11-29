// @vitest-environment jsdom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/preact'
import { html } from 'htm/preact'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { bumpSessionEpoch, authSession } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { LanesTab, routingTargetCandidates } from './lanes-tab'

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
})

const runtime = (id: string, isDefault: boolean) => ({
  id,
  provider: id.split('.')[0],
  provider_id: id.split('.')[0],
  model: id.split('.')[1],
  effective_max_context: 128000,
  max_context_source: 'capability',
  max_output_tokens: 16384,
  is_local: false,
  is_default: isDefault,
  quota_rest: null,
  capabilities: { supports_image_input: true, supports_image_output: true },
})

const optionValuesOf = (container: HTMLElement, input: HTMLInputElement): readonly string[] =>
  [
    ...container.querySelectorAll(
      `datalist[id="${input.getAttribute('list')}"] option`,
    ),
  ].map((option) => (option as HTMLOptionElement).value)

describe('routingTargetCandidates', () => {
  it('names declared lanes and runtimes, a lane before a runtime of the same id, each once', () => {
    expect(
      routingTargetCandidates(
        [{ id: 'openai.gpt-4o' }, { id: 'team' }, { id: undefined }],
        [{ id: 'team' }, { id: 'coding' }],
        ['anthropic.sonnet', 'openai.gpt-4o', undefined],
      ),
    ).toEqual([
      { id: 'team', kind: 'lane' },
      { id: 'coding', kind: 'lane' },
      { id: 'openai.gpt-4o', kind: 'runtime' },
      { id: 'anthropic.sonnet', kind: 'runtime' },
    ])
  })

  it('is empty before anything resolved', () => {
    expect(routingTargetCandidates(undefined, undefined)).toEqual([])
  })
})

describe('LanesTab routing target candidates', () => {
  it('offers a declared lane to the default route and the Keeper assignment, and not to a media override', async () => {
    authSession.value = {
      kind: 'single_user_local',
      mode: 'single_user',
      role: 'admin',
      tokenPresent: true,
      canTokenAdmin: true,
      authMethods: { google: false, github: false, dev_token: false },
      workspaceId: 'default',
    }
    bumpSessionEpoch()

    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input) => {
      const url = new URL(String(input), window.location.origin)
      const json = (body: unknown) =>
        new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })
      if (url.pathname === '/api/v1/runtime/resolved') {
        return json({
          config_path: '/cfg/runtime.toml',
          default_route: 'coding',
          default_runtime: runtime('openai.gpt-4o', true),
          runtimes: [runtime('openai.gpt-4o', true), runtime('anthropic.sonnet', false)],
          lanes: [{ id: 'coding', declared: true, runtime_ids: ['anthropic.sonnet', 'openai.gpt-4o'] }],
          assignments: [],
        })
      }
      if (url.pathname === '/api/v1/dashboard/runtime-probe') {
        return json({
          generated_at: '2026-11-29T00:00:00Z',
          cache_ttl_sec: 30,
          cache_age_sec: 1,
          cache_hit: false,
          refresh_state: 'fresh',
          probe: {
            status: 'ok',
            probe_ok: true,
            checked_at: '2026-11-29T00:00:00Z',
            summary: { runtimes: 2, probed: 2, reachable: 2, failed: 0, skipped: 0, default_runtime_id: 'openai.gpt-4o' },
            providers: [],
            errors: [],
            observations: [],
            limitations: [],
          },
        })
      }
      if (url.pathname === '/api/v1/runtime/config/raw') {
        return json({
          path: '/cfg/runtime.toml',
          source_revision: 'rev-1',
          source_text: '[runtime]\ndefault = "coding"\n\n[runtime.lanes.coding]\ncandidates = ["anthropic.sonnet", "openai.gpt-4o"]\n',
        })
      }
      return json({})
    }))

    const view = render(html`
      <${LanesTab} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    fireEvent.click(view.getByTestId('lane-config-toggle'))

    await waitFor(() => {
      expect(view.getByLabelText('기본 라우트 ID')).toBeTruthy()
    })

    const container = view.container as HTMLElement
    const defaultRoute = view.getByLabelText('기본 라우트 ID') as HTMLInputElement
    // The inputs are drawn before the resolved and probe answers arrive.
    await waitFor(() => {
      expect(optionValuesOf(container, defaultRoute).length).toBeGreaterThan(0)
    })
    expect(optionValuesOf(container, defaultRoute)).toEqual(['coding', 'openai.gpt-4o', 'anthropic.sonnet'])

    const assignment = view.getByLabelText('할당할 Runtime 또는 Lane ID') as HTMLInputElement
    expect(assignment.getAttribute('list')).toBe(defaultRoute.getAttribute('list'))

    const media = view.getByLabelText('Vision Reader 오버라이드') as HTMLInputElement
    expect(media.getAttribute('list')).not.toBe(defaultRoute.getAttribute('list'))
    expect(optionValuesOf(container, media)).toEqual(['openai.gpt-4o', 'anthropic.sonnet'])
  })
})
