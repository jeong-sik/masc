// @vitest-environment jsdom
import { act, fireEvent, render } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { patchbayPath, patchbayTriggerSetupPath, patchbayTriggersOf, patchbayTriggersPath } from '../../routes/paths'
import type { WebhookDeclarationInventory } from '../runtime/addon-webhooks'
import { PatchbayRack } from './patchbay-rack'
import { PatchbayWebhooksDrawer } from './patchbay-webhooks-drawer'
import { PatchbayTriggerWizard } from './patchbay-trigger-wizard'
import {
  jsonResponse,
  makeStubTransport,
  multiPortWebhookDecl,
  setUpWebhooks,
  snapshotWithWebhook,
} from './patchbay-webhooks.test-fixture'

describe('a link that opens the triggers', () => {
  setUpWebhooks()

  it('opens a catalog choice on the target form once, without writing or choosing between two installations', async () => {
    const path = patchbayTriggerSetupPath('wh-github')
    const query = Object.fromEntries(new URL(path, 'https://example.test').searchParams)
    const requestedTriggers = patchbayTriggersOf(query)
    expect(patchbayPath('studio', requestedTriggers)).toContain('choice=wh-github')
    expect(patchbayTriggersOf({ ...query, triggers: 'logs' })).not.toHaveProperty('choiceId')
    const onConsume = vi.fn()
    const mutations: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method && init.method !== 'GET') mutations.push(String(input))
      return jsonResponse({}, 404)
    }) as typeof fetch
    const view = render(html`
      <${PatchbayRack} isAdmin=${true} canWrite=${true}
        transport=${makeStubTransport()} initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl, { ...multiPortWebhookDecl, installationId: 'other' }]}
        requestedTriggers=${requestedTriggers} onConsumeRequestedTriggers=${onConsume} />
    `)
    await view.findByTestId('pb-trigger-wizard-step2')
    expect(onConsume).toHaveBeenCalledTimes(1)
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
    fireEvent.change(view.getByRole('combobox', { name: '저장할 모듈' }), { target: { value: 'other' } })
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/other.out.github_event_2')
    fireEvent.click(view.getByRole('button', { name: '다른 트리거 고르기' }))
    expect(view.getByTestId('pb-wiz-search')).toBeTruthy()
    fireEvent.click(view.getByTestId('pb-wh-mode-logs'))
    fireEvent.click(view.getByTestId('pb-wh-mode-wizard'))
    expect(view.getByTestId('pb-wiz-search')).toBeTruthy()
    expect(mutations).toEqual([])
  })

  it('ignores an unknown catalog ID and preserves an explicit installation as the inventory arrives', async () => {
    const renderPicker = (id: string, declarations: WebhookDeclarationInventory[]) => html`
      <${PatchbayTriggerWizard} declarations=${declarations} loading=${!declarations.length}
        initialChoiceId=${id} preferredInstallationId="second" keepers=${['maker']} groups=${[]}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(renderPicker('unknown', []))
    expect(view.getByTestId('pb-wiz-search')).toBeTruthy()
    view.rerender(renderPicker('wh-github', []))
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
    view.rerender(renderPicker('wh-github', [multiPortWebhookDecl, { ...multiPortWebhookDecl, installationId: 'second' }]))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/second.out.github_event_2')
  })

  it('starts a fresh wizard for a new navigation, even when only the installation changes', () => {
    const declarations = [multiPortWebhookDecl, { ...multiPortWebhookDecl, installationId: 'second' }]
    const drawer = (seq: number, choice: string, install: string) => html`
      <${PatchbayWebhooksDrawer} open=${true} initialTab="wizard" tabRequestSeq=${seq} initialChoiceId=${choice}
        selectedInstallationId=${install} declarations=${declarations} error=${null} loading=${false}
        keepers=${['maker']} onSelectInstallation=${vi.fn()} onClose=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(drawer(1, 'wh-github', 'webhook'))
    const route = () => view.getByTestId('pb-wiz-route-preview').textContent
    expect(route()).toContain('addon:ops/webhook.out.github_event_2')
    view.rerender(drawer(2, 'wh-github', 'second'))
    expect(route()).toContain('addon:ops/second.out.github_event_2')
    view.rerender(drawer(3, 'wh-slack', 'webhook'))
    expect(route()).toContain('addon:ops/webhook.in.act:')
    expect(view.getByTestId('pb-wiz-destination')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '다른 트리거 고르기' }))
    view.rerender(drawer(3, 'wh-slack', 'webhook'))
    expect(view.getByTestId('pb-wiz-search')).toBeTruthy()
  })

  it('builds and strictly parses Patchbay trigger deep-link paths', () => {
    expect(patchbayTriggersPath('wizard', 'webhook')).toBe('/lanes?view=patchbay&triggers=wizard&install=webhook')
    expect(patchbayTriggersPath('logs')).toBe('/lanes?view=patchbay&triggers=logs')
    expect(patchbayTriggersOf({ view: 'patchbay', triggers: 'wizard', install: 'signal-hub' })).toEqual({
      tab: 'wizard',
      installationId: 'signal-hub',
    })
    expect(patchbayTriggersPath('wizard', null, 'builder')).toBe('/lanes?view=patchbay&triggers=wizard&keeper=builder')
    expect(patchbayTriggersOf({ view: 'patchbay', triggers: 'wizard', keeper: 'builder' })).toEqual({
      tab: 'wizard',
      installationId: null,
      keeper: 'builder',
    })
    expect(patchbayTriggersOf({ view: 'patchbay', triggers: 'logs', install: '  ' })).toEqual({
      tab: 'logs',
      installationId: null,
    })
    expect(patchbayTriggersOf({ view: 'patchbay', triggers: 'unknown' })).toBeNull()
    expect(patchbayTriggersOf({ view: 'patchbay' })).toBeNull()
  })

  it('opens Patchbay drawer directly via requestedTriggers deep-link, displays live webhook logs, filters errors, and inspects receipt JSON inline', async () => {
    const idIn = '1'.repeat(64)
    const idRej = '2'.repeat(64)
    const idSlack = '3'.repeat(64)
    const idOlder = '4'.repeat(64)
    const receiptId = `webhook:${'f'.repeat(64)}`
    const requestedUrls: string[] = []

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requestedUrls.push(url)
      if (url === '/api/v1/external-activity') {
        return jsonResponse({
          schema: 'masc.external_activity.v1',
          entries: [
            {
              id: idIn,
              ts: 1_760_000_300,
              service: 'webhook',
              kind: 'webhook_in',
              state: 'received',
              installation: 'webhook',
              label: 'udp-in',
              keeper: null,
              http_status: null,
              receipt_id: receiptId,
              detail: null,
            },
            {
              id: idRej,
              ts: 1_760_000_200,
              service: 'webhook',
              kind: 'webhook_rejected',
              state: 'rejected',
              installation: 'webhook',
              label: 'gh-pr',
              keeper: null,
              http_status: 401,
              receipt_id: null,
              detail: 'signature_invalid',
            },
            {
              id: idSlack,
              ts: 1_760_000_150,
              service: 'slack',
              kind: 'message',
              state: 'received',
              installation: null,
              label: '#general',
              keeper: 'maker',
              http_status: null,
            },
          ],
          next: idSlack,
        })
      }
      if (url === `/api/v1/external-activity?before=${idSlack}`) {
        return jsonResponse({
          schema: 'masc.external_activity.v1',
          entries: [
            {
              id: idOlder,
              ts: 1_760_000_100,
              service: 'webhook',
              kind: 'webhook_out',
              state: 'confirmed',
              installation: 'webhook',
              label: 'slack-out',
              keeper: 'maker',
              http_status: 200,
              receipt_id: null,
              detail: null,
            },
          ],
          next: null,
        })
      }
      if (url === `/api/v1/lane-webhook-receipts/${encodeURIComponent(receiptId)}`) {
        return jsonResponse({
          event_id: receiptId,
          delivery_id: 'udp-deliv-42',
          test_signal: false,
          protocol: 'masc_v1',
          run_id: 'ops',
          installation_id: 'webhook',
          binding_id: 'udp-in',
          output_id: 'udp',
          body_sha256: '9'.repeat(64),
          payload: { hello: 'udp', freq: 1000 },
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const onConsume = vi.fn()
    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
        requestedTriggers=${{ tab: 'logs', installationId: 'webhook' }}
        onConsumeRequestedTriggers=${onConsume}
      />
    `)

    expect(onConsume).toHaveBeenCalledTimes(1)
    await vi.waitFor(() => {
      expect(view.getByTestId(`pb-log-row-${idIn}`)).not.toBeNull()
    })
    // Non-webhook Slack channel activity is excluded; rejected webhook shows HTTP 401 + Korean detail label.
    expect(view.queryByTestId(`pb-log-row-${idSlack}`)).toBeNull()
    expect(view.getByTestId(`pb-log-row-${idRej}`).textContent).toContain('HTTP 401')
    expect(view.getByTestId(`pb-log-row-${idRej}`).textContent).toContain('서명 불일치')

    // Inspect inline receipt payload JSON.
    await act(async () => {
      fireEvent.click(view.getByTestId(`pb-log-receipt-btn-${idIn}`))
    })
    await vi.waitFor(() => {
      expect(view.getByTestId(`pb-log-receipt-body-${idIn}`).textContent).toContain('"hello": "udp"')
    })
    expect(view.getByTestId(`pb-log-receipt-body-${idIn}`).textContent).toContain('udp-deliv-42')

    // Filter to errors hides inbound row and keeps rejected row.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-log-filter-errors'))
    })
    expect(view.queryByTestId(`pb-log-row-${idIn}`)).toBeNull()
    expect(view.queryByTestId(`pb-log-row-${idRej}`)).not.toBeNull()

    // Restore all and paginate to load older outbound row.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-log-filter-all'))
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-log-load-more'))
    })
    await vi.waitFor(() => {
      expect(view.getByTestId(`pb-log-row-${idOlder}`).textContent).toContain('발신 완료 (HTTP 200)')
    })
    expect(requestedUrls).toContain(`/api/v1/external-activity?before=${idSlack}`)
  })

  it('reconciles preferredInstallationId on cold deep-link once declarations finish loading, and reports scanned count honestly when chat activity fills early pages', async () => {
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[]}
        loading=${true}
        preferredInstallationId="webhook"
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)

    // Declarations resolve asynchronously -> Step 2 reconciles onto preferredInstallationId "webhook".
    view.rerender(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        preferredInstallationId="webhook"
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)
    await vi.waitFor(() => {
      expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/webhook.out.udp')
    })
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(false)
    view.unmount()

    // Activity feed with non-webhook chat rows and a remaining nextCursor shows honest scanned count instead of claiming empty ledger.
    let pageCalls = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/external-activity')) {
        pageCalls += 1
        const cursor = String(pageCalls).repeat(64)
        return jsonResponse({
          schema: 'masc.external_activity.v1',
          entries: [{
            id: cursor,
            ts: 1_760_000_500 - pageCalls * 10,
            service: 'slack',
            kind: 'message',
            state: 'received',
            installation: null,
            label: '#chat',
            keeper: 'maker',
            http_status: null,
          }],
          next: cursor,
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const drawerView = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        initialTab="logs"
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        error=${null}
        selectedInstallationId=${null}
        onSelectInstallation=${vi.fn()}
        onClose=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)
    await vi.waitFor(() => {
      expect(drawerView.getByTestId('pb-log-empty').textContent).toContain('최근 외부 활동 3건 중 Webhook')
    })
    expect(pageCalls).toBe(3)
    expect(drawerView.getByTestId('pb-log-load-more')).not.toBeNull()
  })

  it.each(['sourcePath', 'sourceRevision'])('resets transient wizard input after the selected %s changes under the same installation', async field => {
    const wizard = (decl: WebhookDeclarationInventory) => html`
      <${PatchbayTriggerWizard} declarations=${[decl]} preferredInstallationId="webhook" initialChoiceId="wh-github"
        keepers=${[]} groups=${[]} loading=${false} onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />`
    const view = render(wizard(multiPortWebhookDecl))
    const secret = () => view.getByTestId('pb-wiz-secret') as HTMLInputElement
    fireEvent.input(secret(), { target: { value: 'private-wizard-key' } })
    view.rerender(wizard({ ...multiPortWebhookDecl }))
    expect(secret().value).toBe('private-wizard-key')
    view.rerender(wizard({ ...multiPortWebhookDecl, [field]: 'changed' }))
    await vi.waitFor(() => expect(view.getByTestId('pb-wiz-search')).toBeTruthy())
    expect(view.container.textContent).toContain('선택한 모듈이 바뀌어')
    fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github'))
    expect(secret().value).not.toBe('private-wizard-key')
  })

  it.each([true, false])('reconciles a missing selected installation only after an authoritative list (complete=%s)', async complete => {
    const secondDecl: WebhookDeclarationInventory = {
      ...multiPortWebhookDecl,
      installationId: 'webhook-secondary',
      runId: 'alt',
      enabled: false,
      operatorAuthority: false,
      bindings: [],
    }
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl, secondDecl]}
        loading=${false}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github'))
    })
    // Initially picked multiPortWebhookDecl ("webhook").
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/webhook.out.github_event')

    fireEvent.input(view.getByTestId('pb-wiz-secret'), { target: { value: 'private-removed-secret' } })
    // Remove "webhook" while "webhook-secondary" remains -> must stay on fresh module creation with notice, never silently jump to webhook-secondary.
    const refreshed = (loading: boolean) => html`
      <${PatchbayTriggerWizard}
        declarations=${[secondDecl]}
        loading=${loading}
        inventoryRead=${{ id: 2, complete }}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `
    view.rerender(refreshed(true))
    expect((view.getByTestId('pb-wiz-secret') as HTMLInputElement).value).toBe('private-removed-secret')
    view.rerender(refreshed(false))
    if (!complete) {
      expect(view.queryByTestId('pb-trigger-wizard-step2')).toBeNull()
      expect(view.container.textContent).toContain('목록을 일부만')
      return
    }
    await vi.waitFor(() => {
      expect(view.container.textContent).toContain('선택했던 설치 모듈이 목록에서 사라져 새 모듈 자동 생성으로 전환했습니다.')
    })
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).not.toContain('webhook-secondary')
    expect((view.getByTestId('pb-wiz-secret') as HTMLInputElement).value).not.toBe('private-removed-secret')
  })
})
