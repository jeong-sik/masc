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

const optionsOf = (container: HTMLElement, input: HTMLInputElement): readonly HTMLOptionElement[] =>
  [
    ...container.querySelectorAll(
      `datalist[id="${input.getAttribute('list')}"] option`,
    ),
  ].map((option) => option as HTMLOptionElement)

const optionValuesOf = (container: HTMLElement, input: HTMLInputElement): readonly string[] =>
  optionsOf(container, input).map((option) => option.value)

const optionLabelsOf = (container: HTMLElement, input: HTMLInputElement): readonly string[] =>
  optionsOf(container, input).map((option) => option.getAttribute('label') ?? '')

describe('routingTargetCandidates', () => {
  it('names declared lanes and runtimes, a lane before a runtime of the same id, each once', () => {
    expect(
      routingTargetCandidates(
        ['openai.gpt-4o', 'team', 'anthropic.sonnet', 'openai.gpt-4o', ''],
        [
          { id: 'team', declared: true },
          { id: 'coding', declared: true },
        ],
      ),
    ).toEqual([
      { id: 'team', kind: 'lane' },
      { id: 'coding', kind: 'lane' },
      { id: 'openai.gpt-4o', kind: 'runtime' },
      { id: 'anthropic.sonnet', kind: 'runtime' },
    ])
  })

  it('offers a lane the document reports as not declared as the runtime it is', () => {
    // A Keeper assigned to a bare runtime id resolves through a lane that no
    // table declares; the document lists it among the lanes, not declared.
    expect(
      routingTargetCandidates(
        ['openai.gpt-4o', 'anthropic.sonnet'],
        [
          { id: 'coding', declared: true },
          { id: 'anthropic.sonnet', declared: false },
        ],
      ),
    ).toEqual([
      { id: 'coding', kind: 'lane' },
      { id: 'openai.gpt-4o', kind: 'runtime' },
      { id: 'anthropic.sonnet', kind: 'runtime' },
    ])
  })

  it('is empty before anything resolved', () => {
    expect(routingTargetCandidates([], undefined)).toEqual([])
  })
})

describe('LanesTab routing target candidates', () => {
  it('lists targets for each routing form and rejects a stale API concurrency edit', async () => {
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

    const configRevision = 'a'.repeat(64)
    const routingWrites: unknown[] = []
    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      const url = new URL(String(input), window.location.origin)
      const json = (body: unknown) =>
        new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })
      if (url.pathname === '/api/v1/runtime/resolved') {
        return json({
          config_path: '/cfg/runtime.toml',
          default_route: 'coding',
          default_runtime: runtime('openai.gpt-4o', true),
          runtimes: [
            { ...runtime('openai.gpt-4o', true), api_max_concurrent: 8 },
            runtime('anthropic.sonnet', false),
            { ...runtime('openai.gpt-4o', false), id: 'coding', credential_refused_at: 123 },
          ],
          lanes: [
            { id: 'coding', declared: true, runtime_ids: ['anthropic.sonnet', 'openai.gpt-4o'] },
            // A Keeper assigned to the bare runtime id anthropic.sonnet.
            { id: 'anthropic.sonnet', declared: false, runtime_ids: ['anthropic.sonnet'] },
          ],
          assignments: [
            {
              keeper: 'research-a',
              assignment_source: 'explicit',
              resolved: { kind: 'lane', id: 'anthropic.sonnet' },
            },
          ],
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
            source: 'runtime.toml',
            status: 'ok',
            probe_ok: true,
            checked_at: '2026-11-29T00:00:00Z',
            summary: { runtimes: 1, probed: 1, reachable: 1, failed: 0, skipped: 0, default_runtime_id: 'openai.retired' },
            providers: [{
              runtime_id: 'openai.retired',
              provider_id: 'openai',
              provider_display_name: 'OpenAI',
              model_id: 'retired',
              model_api_name: 'retired',
              protocol: 'openai',
              runtime_kind: 'http',
              transport: 'http',
              auth_kind: 'bearer',
              credential_required: true,
              auth_present: true,
              status: 'reachable',
              reachable: true,
              http_status: 200,
              latency_ms: 50,
              model_count: null,
              content_type: null,
              downloaded_bytes: null,
              endpoint_url: null,
              probe_url: null,
              error: null,
              checked_at: '2026-11-29T00:00:00Z',
            }],
            errors: [],
            observations: [],
            limitations: [],
          },
        })
      }
      if (url.pathname === '/api/v1/runtime/config/routing' && init?.method === 'POST') {
        routingWrites.push(JSON.parse(String(init.body)))
        return new Response(JSON.stringify({ error: 'runtime configuration changed' }), {
          status: 409,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.pathname === '/api/v1/runtime/config/raw') {
        return json({
          path: '/cfg/runtime.toml',
          source_revision: configRevision,
          source_text: '[runtime]\ndefault = "coding"\n\n[runtime.lanes.coding]\ncandidates = ["anthropic.sonnet", "openai.gpt-4o"]\n',
        })
      }
      return json({})
    })
    vi.stubGlobal('fetch', fetchMock)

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
      expect(resourceCache.observe('runtime:probe').value.kind).toBe('value')
      expect(optionValuesOf(container, defaultRoute)).toContain('coding')
    })
    expect(optionValuesOf(container, defaultRoute)).toEqual(['coding', 'openai.gpt-4o', 'anthropic.sonnet'])
    // The declared lane says so; the bare runtime id an assignment resolves
    // through does not pose as a lane.
    expect(optionLabelsOf(container, defaultRoute)).toEqual([
      'coding (lane)',
      expect.stringMatching(/^openai\.gpt-4o( \(.+\))?$/),
      expect.stringMatching(/^anthropic\.sonnet( \(.+\))?$/),
    ])

    const assignment = view.getByLabelText('할당할 Runtime 또는 Lane ID') as HTMLInputElement
    expect(assignment.getAttribute('list')).toBe(defaultRoute.getAttribute('list'))

    const media = view.getByLabelText('Vision Reader 오버라이드') as HTMLInputElement
    expect(media.getAttribute('list')).not.toBe(defaultRoute.getAttribute('list'))
    expect(optionValuesOf(container, media)).toEqual(['openai.gpt-4o', 'anthropic.sonnet', 'coding'])
    expect(optionLabelsOf(container, media)).toContain('coding (인증 거부)')

    const runtimeSelect = () =>
      view.getByLabelText('동시 실행 한도를 변경할 API 런타임') as HTMLSelectElement
    const concurrencyLimit = () => view.getByLabelText('동시 실행 한도') as HTMLInputElement
    await waitFor(() => expect(runtimeSelect().disabled).toBe(false))
    expect(Array.from(runtimeSelect().options, option => option.value)).toEqual(['', 'openai.gpt-4o'])
    fireEvent.input(runtimeSelect(), { target: { value: 'openai.gpt-4o' } })
    await waitFor(() => expect(concurrencyLimit().value).toBe('8'))
    fireEvent.input(concurrencyLimit(), { target: { value: '4' } })
    await waitFor(() => expect(concurrencyLimit().value).toBe('4'))
    fireEvent.submit(concurrencyLimit().form!)
    await waitFor(() => expect(routingWrites).toEqual([{
      action: 'api_concurrency',
      runtime_id: 'openai.gpt-4o',
      max_concurrent: 4,
      expected_source_revision: configRevision,
    }]))
    await waitFor(() => expect(view.getByRole('alert').textContent).toContain('runtime configuration changed'))
    expect(concurrencyLimit().disabled).toBe(true)
    expect(view.queryByTestId('default-route-liveness-badge')).toBeNull()
    fireEvent.input(assignment, { target: { value: 'coding' } })
    expect(view.queryByTestId('assign-runtime-liveness-badge')).toBeNull()
  })
})
