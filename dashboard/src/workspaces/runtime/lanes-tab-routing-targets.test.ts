// @vitest-environment jsdom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { bumpSessionEpoch, authSession } from '../../core/auth'
import * as runtimeApi from '../../api/dashboard-runtime'
import { committedRuntimeTomlConfigFixture } from '../../lib/runtime-config-receipt.test-fixture'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isRuntimeResolvedGqlUrl, runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { LanesTab, routingTargetCandidates } from './lanes-tab'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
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
  standing: UNVERIFIED,
  last_success: null,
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
  it('shows observed account slots and refreshes their sample on demand', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()
    let reads = 0
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const body = isRuntimeResolvedGqlUrl(String(input)) ? runtimeResolvedGqlBody({
        generated_at_iso: '2026-12-01T00:00:00Z',
        config_path: null, default_route: null, default_runtime: null, lanes: [], exact_lanes: { state: 'read', lanes: [] }, assignments: [],
        runtimes: [runtime('openai.gpt-4o', false)],
        provider_admission: [{
          runtime_id: 'openai.gpt-4o',
          admission: {
            scope: 'process_endpoint_credential', declared_max: 4, enforced_for_runtime: true,
            snapshot: { max_slots: 4, active: 4, available: 0, queue_length: reads++ === 0 ? 20 : 3 },
          },
        }],
      }) : {}
      return new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })
    })
    vi.stubGlobal('fetch', fetchMock)
    const view = render(html`<${RoutedScreen} screen=${LanesTab} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const section = await view.findByRole('region', { name: '제공자 동시 요청 슬롯' })
    const observedCells = () => Array.from(section.querySelectorAll('tbody td'), cell => cell.textContent)
    expect(observedCells()).toEqual(['openai.gpt-4o', '4', '4 / 4', '0', '20'])
    fireEvent.click(view.getByRole('button', { name: '슬롯 새로 고침' }))
    await waitFor(() => expect(observedCells()).toEqual(['openai.gpt-4o', '4', '4 / 4', '0', '3']))
    expect(reads).toBe(2)
  })

  it('lists targets for each routing form and rejects a stale API concurrency edit', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()

    const configRevision = 'a'.repeat(64)
    const routingWrites: unknown[] = []
    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      const url = new URL(String(input), window.location.origin)
      const json = (body: unknown) =>
        new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })
      if (isRuntimeResolvedGqlUrl(String(input))) {
        return json(runtimeResolvedGqlBody({
          config_path: '/cfg/runtime.toml',
          default_route: 'coding',
          default_runtime: runtime('openai.gpt-4o', true),
          // Both named runtimes have answered; only openai.gpt-4o reads
          // images. The runtime named like the lane is blocked.
          // openai.gpt-image only makes images, and image generation records
          // no answer, so it never reads verified.
          runtimes: [
            { ...runtime('openai.gpt-4o', true), api_max_concurrent: 8, standing: standingOf('verified') },
            {
              ...runtime('anthropic.sonnet', false),
              standing: standingOf('verified'),
              capabilities: { supports_image_input: false, supports_image_output: false },
            },
            { ...runtime('openai.gpt-4o', false), id: 'coding', account_fact_noted_at: 123, standing: standingOf('blocked_account', 'credential') },
            {
              ...runtime('openai.gpt-image', false),
              capabilities: { supports_image_input: false, supports_image_output: true },
            },
          ],
          lanes: [
            { id: 'coding', declared: true, runtime_ids: ['anthropic.sonnet', 'openai.gpt-4o'] },
            // A Keeper assigned to the bare runtime id anthropic.sonnet.
            { id: 'anthropic.sonnet', declared: false, runtime_ids: ['anthropic.sonnet'] },
          ],
          exact_lanes: { state: 'read', lanes: [] }, assignments: [
            {
              keeper: 'research-a',
              assignment_source: 'explicit',
              resolved: { kind: 'lane', id: 'anthropic.sonnet' },
            },
          ],
        }))
      }
      if (url.pathname === '/graphql' && url.searchParams.get('operationName') === 'LanesTabRuntimeProbeQuery') {
        return json({
          data: {
            runtimeProbe: {
              generatedAt: '2026-11-29T00:00:00Z',
              cacheTtlSec: 30,
              cacheAgeSec: 1,
              cacheHit: false,
              refreshState: 'FRESH',
              probe: {
                status: 'OK',
                probeOk: true,
                summary: { runtimes: 1, probed: 1, reachable: 1, failed: 0, skipped: 0, defaultRuntimeId: 'openai.retired' },
                providers: [{
                  runtimeId: 'openai.retired',
                  transport: 'HTTP',
                  status: 'REACHABLE',
                  reachable: true,
                  httpStatus: 200,
                  latencyMs: 50,
                  error: null,
                  checkedAt: '2026-11-29T00:00:00Z',
                }],
                errors: [],
                observations: [],
                limitations: [],
              },
            },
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
      if (url.pathname === '/graphql' && url.searchParams.get('operationName') === 'LanesTabRuntimeConfigRawQuery') {
        return json({
          data: {
            runtimeConfigRaw: {
              path: '/cfg/runtime.toml',
              sourceRevision: configRevision,
              sourceText: '[runtime]\ndefault = "coding"\n\n[runtime.lanes.coding]\ncandidates = ["anthropic.sonnet", "openai.gpt-4o"]\n',
            },
          },
        })
      }
      return json({})
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${RoutedScreen} screen=${LanesTab} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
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
    expect(optionLabelsOf(container, defaultRoute)).toEqual(['coding (레인)', 'gpt-4o (openai)', 'sonnet (anthropic)'])

    const assignment = view.getByLabelText('할당할 Runtime 또는 Lane ID') as HTMLInputElement
    expect(assignment.getAttribute('list')).toBe(defaultRoute.getAttribute('list'))

    const media = view.getByLabelText('Vision Reader 오버라이드') as HTMLInputElement
    expect(media.getAttribute('list')).not.toBe(defaultRoute.getAttribute('list'))
    // Only a runtime that has answered and reads images: not the blocked
    // `coding`, not `anthropic.sonnet`, which reads no images.
    expect(optionValuesOf(container, media)).toEqual(['openai.gpt-4o'])
    // Image generation records no answer, so a runtime that makes images is
    // suggested unless it is held back: openai.gpt-image, not the blocked
    // `coding`.
    const imageGenerator = view.getByLabelText('Image Generator 오버라이드') as HTMLInputElement
    expect(optionValuesOf(container, imageGenerator)).toEqual(['openai.gpt-4o', 'openai.gpt-image'])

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

  it('cannot clear the spare while its saved value is loading or unreadable', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()
    const write = vi.spyOn(runtimeApi, 'patchRuntimeSpare')
    let fail!: () => void
    const pending = new Promise<void>(resolve => { fail = resolve })
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input) => {
      if (isRuntimeResolvedGqlUrl(String(input))) await pending
      return new Response('{}', { status: 503 })
    }))
    const view = render(html`<${RoutedScreen} screen=${LanesTab} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(view.getByTestId('lane-config-toggle'))
    const input = view.getByLabelText('예비 레인 ID') as HTMLInputElement
    const check = () => {
      expect(input.form!.querySelector('button')!.disabled).toBe(true)
      fireEvent.submit(input.form!)
      expect(write).not.toHaveBeenCalled()
    }
    check()
    fail()
    await waitFor(() => expect(resourceCache.observe('runtime:resolved').value.kind).toBe('failed'))
    check()
  })

  it('keeps a later edit across a spare save and a refused clear, then accepts an intentional clear', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()
    let saved: string | null = 'primary'
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input) => {
      const body = isRuntimeResolvedGqlUrl(String(input))
        ? runtimeResolvedGqlBody({ spare_lane: saved, lanes: [
          { id: 'primary', declared: true, runtime_ids: [] },
          { id: 'backup', declared: true, runtime_ids: [] },
          { id: 'implicit', declared: false, runtime_ids: [] },
        ] }) : {}
      return new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })
    }))
    let finish!: () => void
    const pending = new Promise<void>(resolve => { finish = resolve })
    const write = vi.spyOn(runtimeApi, 'patchRuntimeSpare').mockImplementation(async (lane, options) => {
      options?.beforeDispatch?.()
      await pending
      saved = lane
      return runtimeApi.announceRuntimeTomlCommit(committedRuntimeTomlConfigFixture({
        ok: true, path: '/cfg/runtime.toml', file_name: 'runtime.toml', source_text: '[runtime]\n',
      }), options)
    })
    const view = render(html`<${RoutedScreen} screen=${LanesTab} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(view.getByTestId('lane-config-toggle'))
    const input = view.getByLabelText('예비 레인 ID') as HTMLInputElement
    const apply = input.form!.querySelector('button')!
    await waitFor(() => expect(input.value).toBe('primary'))
    expect(optionValuesOf(view.container, input)).toEqual(['primary', 'backup'])
    fireEvent.input(input, { target: { value: 'backup' } })
    fireEvent.click(apply)
    expect(write.mock.calls[0]?.[0]).toBe('backup')
    fireEvent.input(input, { target: { value: '' } })
    finish()
    await waitFor(() => expect(resourceCache.observe('runtime:resolved').value).toMatchObject({
      kind: 'value', data: { spare_lane: 'backup' }, stale: false,
    }))
    expect(input.value).toBe('')
    write.mockRejectedValueOnce(new runtimeApi.RuntimeTomlSaveRejected('refused'))
    fireEvent.click(apply)
    await waitFor(() => expect(view.container.textContent).toContain('refused'))
    expect(input.value).toBe('')
    fireEvent.click(apply)
    await waitFor(() => expect(saved).toBeNull())
    expect(write.mock.calls.map(([lane]) => lane)).toEqual(['backup', null, null])
    expect(input.value).toBe('')
  })
})
