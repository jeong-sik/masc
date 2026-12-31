// @vitest-environment jsdom
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { shellToasts } from '../../shell/shell-state'
import {
  laneAddonDeclarationRelayData,
  laneAddonDeclarationSourcePath,
} from '../../test-support/lane-addons-graphql'
import { PatchbayTriggerWizard } from './patchbay-trigger-wizard'
import type { WizardWireOutcome } from './patchbay-wizard-wire'
import { jsonResponse, multiPortWebhookDecl, setUpWebhooks, triggerEditor } from './patchbay-webhooks.test-fixture'

describe('keys and tokens in the wizard', () => {
  setUpWebhooks()

  async function startDiscord(retryStatus: 'accepted' | 409 | 413 | 'occupied' | 'published' | 'partial' | 'changed'
    | 'switch' | 'gone' | 'leave' | 'wrong receipt' | 'first conflict' | 'another revision' | 'missing now'
    | 'appears' | 'late inspection') {
    const before = new Set(shellToasts.peek().map(toast => toast.id))
    const newToasts = () => shellToasts.peek().filter(toast => !before.has(toast.id))
    const calls: string[] = []
    const editedBaseTexts: string[] = []
    const editor = triggerEditor()
    const createdTexts: string[] = []
    const keys: { key: string; create_only?: boolean; expected_source_revision: string }[] = []
    let inspections = 0
    let release!: () => void
    const keyReply = new Promise<void>(resolve => { release = resolve })
    const fromStart = retryStatus === 'first conflict' || retryStatus === 'another revision' || retryStatus === 'missing now'
    const hold = retryStatus === 'switch' || retryStatus === 'gone' || retryStatus === 'leave'

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      calls.push(`${init?.method ?? 'GET'} ${url}`)
      if (url === '/api/v1/lane-addons/webhooks?installation_id=webhook-hub') {
        inspections++
        if (retryStatus === 'late inspection') await keyReply
        const published = (fromStart && retryStatus !== 'missing now')
          || retryStatus === 'published' || ((retryStatus === 'occupied' || retryStatus === 'appears') && inspections > 1)
        const revision = retryStatus === 'changed' || retryStatus === 'another revision' ? '3' : '1'
        return editor.inventory('webhook-hub', 'default', revision.repeat(64), published ? 'ready' : 'missing', retryStatus !== 'partial')
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        if (body.mode === 'create') createdTexts.push(String(body.source_text))
        const rev = body.mode === 'create' ? '1'.repeat(64) : '2'.repeat(64)
        return jsonResponse({
          document: {
            file_name: String(body.file_name),
            source_path: `/cfg/lane-addons/${String(body.file_name)}`,
            source_text: String(body.source_text),
            source_revision: rev,
            installation_id: String(body.file_name).replace(/\.toml$/, ''),
            enabled: true,
            run_id: 'default',
            binding: { sources: [] },
            webhook_ports: editor.ports,
            validation: { valid: true, messages: [] },
          },
          application: 'pending_reconciliation',
          write: { state: body.mode === 'create' ? 'created' : 'saved', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        editedBaseTexts.push(String(body.source_text))
        return editor.edit(init)
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        keys.push(JSON.parse(String(init.body)))
        if ((fromStart && keys.length === 1) || (retryStatus === 'occupied' && keys.length === 2)) {
          return jsonResponse({ code: 'credential_exists', error: 'conflict' }, 409)
        }
        if (keys.length === 1) return jsonResponse({ error: 'temporary keystore lock' }, 503)
        if (hold) await keyReply
        if (retryStatus === 409 || retryStatus === 413) return jsonResponse({ error: 'refused' }, retryStatus)
        return jsonResponse({ state: 'provisioned', installation_id: 'webhook-hub',
          binding_id: retryStatus === 'wrong receipt' ? 'another-binding' : 'alert-discord' })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const wiredCalls: Array<{ fromJack: string; toJack: string }> = []
    const onWireCable = vi.fn(async (fromJack: string, toJack: string): Promise<WizardWireOutcome> => {
      wiredCalls.push({ fromJack, toJack })
      return { state: 'saved', patchName: 'trigger-flow', patchEnabled: false, fromJack, toJack }
    })

    const wizard = (id: number, complete: boolean, moved = false) => html`
      <${PatchbayTriggerWizard}
        declarations=${[]}
        keepers=${moved && retryStatus === 'gone' ? ['somebody-else'] : ['maker']}
        groups=${[{ id: 'ops', name: 'Ops Team' }]}
        wirePatch=${{ kind: 'saved', id: moved && retryStatus !== 'gone' ? 'other' : 'trigger-flow', name: 'Alerts', enabled: false }}
        onSelectInstallation=${vi.fn()}
        inventoryRead=${{ id, complete }}
        onRefreshAll=${() => 2}
        onWireCable=${onWireCable}
      />
    `
    const view = render(wizard(0, true))

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-wh-discord'))
    })
    expect(view.queryByTestId('pb-wiz-route-preview')).toBeNull()
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-target-keeper-maker'))
      fireEvent.input(view.getByTestId('pb-wiz-destination'), {
        target: { value: 'https://discord.com/api/webhooks/123/secret-token' },
      })
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })

    await view.findByTestId('pb-trigger-wizard-done')
    // Atomic single-write creation: declaration/edit precedes a single POST /declaration (mode: 'create').
    // The new module names the carried webhook package, so the catalog is not read.
    expect(editedBaseTexts).toHaveLength(1)
    expect(editedBaseTexts[0]).toContain('package = "webhook"\n')
    expect(editedBaseTexts[0]).not.toContain('signal-triggers')
    expect(createdTexts).toHaveLength(1)
    expect(createdTexts[0]).toContain('package = "webhook"\n')
    expect(calls).not.toContain('GET /api/v1/lane-addons/package-catalog')
    expect(calls.filter((c) => c === 'POST /api/v1/lane-addons/declaration')).toHaveLength(1)
    expect(calls.indexOf('POST /api/v1/lane-addons/declaration/edit')).toBeLessThan(
      calls.indexOf('POST /api/v1/lane-addons/declaration'),
    )
    expect(wiredCalls).toEqual([])
    expect(inspections).toBe(0)
    expect(view.getByTestId('pb-wiz-wire-status').getAttribute('data-tone')).toBe('warn')
    expect(view.getByTestId('pb-wiz-wire-status').textContent).toContain('keeper:maker.out.turn_closed')
    expect(view.queryByTestId('pb-wiz-activate-patch')).toBeNull()
    expect(view.getByRole('link', { name: /이 연결의 타임라인/ }).getAttribute('href'))
      .toBe('#/keepers?view=connectors&installation=webhook-hub&binding=alert-discord')
    expect(keys).toHaveLength(1)
    expect(keys[0]).toMatchObject({ create_only: true, expected_source_revision: '1'.repeat(64) })
    if (!fromStart) {
      expect(view.getByTestId('pb-trigger-wizard-done').textContent).toContain('서명 키 등록을 확인하지 못했습니다')
      expect(view.getByTestId('pb-trigger-wizard-done').textContent).toContain('temporary keystore lock')
    }
    const press = async (name: string) => {
      const button = view.getByRole('button', { name })
      await act(async () => {
        fireEvent.click(button)
        fireEvent.click(button)
      })
    }
    const inspect = () => press('키 상태만 확인')
    const retry = () => press('서명 키 다시 저장 후 연결')
    const replace = () => press('이 키로 교체하고 이어가기')
    const expectConnected = () => {
      expect(wiredCalls).toEqual([{
        fromJack: 'keeper:maker.out.turn_closed',
        toJack: 'addon:default/webhook-hub.in.act:alert_discord',
      }])
      expect(view.queryByRole('button', { name: /서명 키 다시 저장|이 키로 교체하고 이어가기/ })).toBeNull()
      expect(view.queryByTestId('pb-wiz-test-poke')).toBeNull()
      expect(view.getByTestId('pb-wiz-wire-status').getAttribute('data-tone')).toBe('warn')
      expect(view.getByTestId('pb-wiz-wire-status').textContent).toContain('현재 패치가 꺼져')
      expect(view.getByTestId('pb-trigger-wizard-done').textContent).not.toContain('temporary keystore lock')
      expect(newToasts()).toEqual([])
    }
    return { view, keys, wiredCalls, retry, replace, release, expectConnected, inspect, calls, newToasts,
      inspections: () => inspections,
      refresh: (id: number, complete: boolean, moved = false) => view.rerender(wizard(id, complete, moved)) }
  }

  it('checks a fresh inventory and sends one conditional key retry before drawing the selected cable', async () => {
    const flow = await startDiscord('accepted')
    await flow.retry()
    expect(flow.inspections()).toBe(1)
    expect(flow.keys).toEqual([flow.keys[0], flow.keys[0]])
    flow.expectConnected()
  })

  it.each(['accepted', 'published', 'partial', 'appears'] as const)(
    'lets an operator inspect the key slot without writing it or wiring a cable (%s)', async scenario => {
      const flow = await startDiscord(scenario)
      const count = flow.calls.length
      await flow.inspect()
      expect(flow.calls.slice(count)).toEqual(['GET /api/v1/lane-addons/webhooks?installation_id=webhook-hub'])
      expect(flow.newToasts()).toEqual([])
      expect(flow.keys).toHaveLength(1)
      expect(flow.wiredCalls).toHaveLength(0)
      const notice = () => flow.view.getByRole('alert').textContent
      if (scenario === 'partial') {
        expect(notice()).toContain('키 상태를 확인할 수 없어')
        return
      }
      if (scenario === 'published') {
        expect(notice()).toContain('기존 키를 변경하지 않았습니다')
        expect(flow.view.getByRole('button', { name: '이 키로 교체하고 이어가기' })).toBeTruthy()
        return
      }
      expect(notice()).toContain('등록된 키가 없습니다')
      await flow.retry()
      expect(flow.inspections()).toBe(2)
      if (scenario === 'appears') {
        expect(flow.keys).toHaveLength(1)
        expect(flow.wiredCalls).toHaveLength(0)
        expect(notice()).toContain('기존 키를 변경하지 않았습니다')
      } else flow.expectConnected()
    })

  it('drops the late read on pagehide without reviving the key or the connection plan', async () => {
    const flow = await startDiscord('late inspection')
    await flow.inspect()
    const retry = flow.view.getByRole('button', { name: /서명 키 다시 저장/ })
    expect(retry).toHaveProperty('disabled', true)
    await act(async () => {
      window.dispatchEvent(new Event('pagehide'))
      flow.release()
    })
    expect(flow.inspections()).toBe(1)
    expect(flow.keys).toHaveLength(1)
    expect(flow.wiredCalls).toHaveLength(0)
    expect(flow.view.queryByRole('button', { name: /키 상태만 확인|서명 키 다시 저장|이 키로 교체/ })).toBeNull()
    expect(flow.view.getByRole('alert').textContent).toContain('입력한 키를 지웠습니다')
  })

  it('keeps an unconfirmed key until a complete post-save inventory rules out its declaration', async () => {
    const { view, refresh, keys, wiredCalls } = await startDiscord('accepted')
    refresh(1, true)
    expect(view.queryByTestId('pb-trigger-wizard-done')).not.toBeNull()
    refresh(2, false)
    expect(view.queryByTestId('pb-trigger-wizard-done')).not.toBeNull()
    refresh(3, true)
    expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
    expect(view.container.textContent).not.toContain('secret-token')
    expect(keys).toHaveLength(1)
    expect(wiredCalls).toHaveLength(0)
  })

  it('does not replace a key for an automatic connection whose patch has changed', async () => {
    const flow = await startDiscord('first conflict')
    flow.refresh(1, true, true)
    await flow.replace()
    expect(flow.inspections()).toBe(1)
    expect(flow.keys).toHaveLength(1)
    expect(flow.wiredCalls).toHaveLength(0)
    expect(flow.view.getByRole('alert').textContent).toContain('키를 교체하지 않았습니다')
  })

  it.each(['first conflict', 'published', 'occupied'] as const)(
    'preserves the planned cable and uses the original key only after explicit replacement (%s)', async scenario => {
      const flow = await startDiscord(scenario)
      if (scenario !== 'first conflict') await flow.retry()
      expect(flow.keys.map(key => key.create_only)).toEqual(scenario === 'occupied' ? [true, true] : [true])
      expect(flow.wiredCalls).toHaveLength(0)
      expect(flow.view.getByRole('alert').textContent).toContain('기존 키를 변경하지 않았습니다')
      expect(flow.view.container.textContent).not.toContain(flow.keys[0]!.key)
      await flow.replace()
      expect(flow.inspections()).toBe(scenario === 'first conflict' ? 1 : 2)
      expect(flow.keys).toHaveLength(scenario === 'occupied' ? 3 : 2)
      const { create_only, ...original } = flow.keys[0]!
      expect(create_only).toBe(true)
      expect(flow.keys.at(-1)).toEqual(original)
      flow.expectConnected()
    })

  it.each([409, 413, 'partial', 'changed', 'wrong receipt', 'another revision', 'missing now'] as const)(
    'keeps the cable unwritten across refusal or a changed inventory (%s)', async scenario => {
      const flow = await startDiscord(scenario)
      const { view, wiredCalls, keys } = flow
      if (scenario === 'another revision' || scenario === 'missing now') await flow.replace()
      else await flow.retry()
      expect(flow.inspections()).toBe(1)
      expect(wiredCalls).toHaveLength(0)
      expect(keys.map(key => key.create_only)).toEqual(
        scenario === 409 || scenario === 413 || scenario === 'wrong receipt' ? [true, true] : [true])
      if (scenario === 'partial' || scenario === 'missing now' || scenario === 'wrong receipt') {
        const expected = scenario === 'partial' ? '키 상태를 확인할 수 없어'
          : scenario === 'missing now' ? '등록된 키가 없습니다' : '요청한 연결의 키 등록을 확인하지 못했습니다'
        expect(view.getByRole('alert').textContent).toContain(expected)
        expect(view.getByRole('button', { name: /서명 키 다시 저장/ })).toHaveProperty('disabled', false)
      } else {
        expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
        expect(view.container.textContent).toContain(scenario === 413 ? '키 길이' : '연결 설정이나 권한이 바뀌었습니다')
      }
    })

  it.each(['switch', 'gone', 'leave'] as const)('checks the target again after a delayed key receipt (%s)', async scenario => {
    const { view, retry, keys, refresh, wiredCalls, release } = await startDiscord(scenario)
    await retry()
    expect(keys).toHaveLength(2)
    expect(wiredCalls).toHaveLength(0)
    if (scenario === 'leave') await act(async () => { window.dispatchEvent(new Event('pagehide')) })
    else refresh(1, true, true)
    await act(async () => { release() })
    expect(wiredCalls).toHaveLength(0)
    expect(view.queryByRole('button', { name: /서명 키 다시 저장/ })).toBeNull()
    if (scenario !== 'leave') expect(view.getByTestId('pb-wiz-wire-status').textContent).toContain('대상이 바뀌어')
  })

  it.each(['leave', 'move'])('preserves the original connection during a key write (%s)', async scenario => {
    let resolveKeyProvision: ((res: Response) => void) | null = null
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (laneAddonDeclarationSourcePath(input, init) !== null) {
        return Promise.resolve(jsonResponse(laneAddonDeclarationRelayData({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nenabled = true\noperator_authority = true\n',
          source_revision: 'a'.repeat(64),
          installation_id: 'webhook',
          enabled: true,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [],
          validation: { valid: true, messages: [] },
        })))
      }
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return Promise.resolve(jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "udp-in"\n` }))
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return Promise.resolve(jsonResponse({
          document: {
            file_name: 'webhook.toml',
            source_path: '/cfg/lane-addons/webhook.toml',
            source_text: String(body.source_text),
            source_revision: 'd'.repeat(64),
            installation_id: 'webhook',
            enabled: true,
            run_id: 'ops',
            binding: { sources: [] },
            webhook_ports: [{ id: 'udp-in', direction: 'inbound', port: 'udp' }],
            validation: { valid: true, messages: [] },
          },
          application: 'pending_reconciliation',
          write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null },
        }))
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        return new Promise<Response>((resolve) => {
          resolveKeyProvision = resolve
        })
      }
      return Promise.resolve(jsonResponse({}, 404))
    }) as typeof fetch

    if (scenario === 'move') {
      const wire = vi.fn()
      const open = (id: string) => html`
        <${PatchbayTriggerWizard} declarations=${[multiPortWebhookDecl]} keepers=${['maker']} groups=${[]}
          initialChoiceId="sig-udp" wirePatch=${{ kind: 'saved', id, name: '방송', enabled: true }}
          onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} onWireCable=${wire} />
      `
      const moved = render(open('north'))
      expect(moved.getByTestId('pb-wiz-route-preview').textContent).toContain('방송 (north)')
      fireEvent.submit(moved.getByTestId('pb-trigger-wizard-step2'))
      await waitFor(() => expect(resolveKeyProvision).not.toBeNull())
      moved.rerender(open('south'))
      await act(async () => {
        resolveKeyProvision?.(jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'udp-in' }))
      })
      expect(wire).not.toHaveBeenCalled()
      expect(moved.getByTestId('pb-wiz-wire-status').textContent).toContain('자동 연결을 건너뛰었습니다')
      return
    }

    const onRefreshAll = vi.fn()
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${onRefreshAll}
      />
    `)

    // IME Escape must not clear the search input while composing (keyCode 229).
    const searchInput = view.getByTestId('pb-wiz-search') as HTMLInputElement
    await act(async () => {
      fireEvent.input(searchInput, { target: { value: 'udp' } })
    })
    await act(async () => {
      fireEvent.keyDown(searchInput, { key: 'Escape', keyCode: 229 })
    })
    expect(searchInput.value).toBe('udp')

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })
    fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    await waitFor(() => expect(resolveKeyProvision).not.toBeNull())

    // Unmount wizard while Step 3 (provision) is still pending after POST /declaration saved.
    view.unmount()
    await act(async () => {
      resolveKeyProvision?.(jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'udp-in' }))
      await Promise.resolve()
    })
    expect(onRefreshAll).toHaveBeenCalledTimes(1)

    const reopened = render(html`
      <${PatchbayTriggerWizard} declarations=${[multiPortWebhookDecl]} keepers=${['maker']} groups=${[]}
        initialChoiceId="sig-udp" onSelectInstallation=${vi.fn()} onRefreshAll=${onRefreshAll} />
    `)
    expect(reopened.getByTestId('pb-wiz-restored').textContent).toContain('webhook.toml')
    expect(reopened.queryByTestId('pb-trigger-wizard-step2')).toBeNull()
  })

  it('warns when the cable is only in an unsaved draft', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (laneAddonDeclarationSourcePath(input, init) !== null) {
        return jsonResponse(laneAddonDeclarationRelayData({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nenabled = true\noperator_authority = true\n',
          source_revision: 'a'.repeat(64),
          installation_id: 'webhook',
          enabled: true,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [],
          validation: { valid: true, messages: [] },
        }))
      }
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "udp-in"\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({
          document: {
            file_name: 'webhook.toml',
            source_path: '/cfg/lane-addons/webhook.toml',
            source_text: String(body.source_text),
            source_revision: 'd'.repeat(64),
            installation_id: 'webhook',
            enabled: true,
            run_id: 'ops',
            binding: { sources: [] },
            webhook_ports: [{ id: 'udp-in', direction: 'inbound', port: 'udp' }],
            validation: { valid: true, messages: [] },
          },
          application: 'pending_reconciliation',
          write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        return jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'udp-in' })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const draftView = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${['maker']}
        groups=${[]}
        wirePatch=${{ kind: 'draft', id: 'unsaved-flow', name: '', enabled: true }}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
        onWireCable=${async (fromJack: string, toJack: string): Promise<WizardWireOutcome> => ({
          state: 'already_wired',
          patchName: 'unsaved-flow',
          patchEnabled: true,
          unsavedDraft: true,
          fromJack,
          toJack,
        })}
      />
    `)
    await act(async () => {
      fireEvent.click(draftView.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(draftView.getByTestId('pb-trigger-wizard-step2'))
    })
    expect((await draftView.findByTestId('pb-wiz-wire-status')).getAttribute('data-tone')).toBe('warn')
    expect(draftView.getByTestId('pb-wiz-wire-status').textContent).toContain('아직 저장되지 않았습니다')
  })

  it.each(['retry', 'conflict'])('keeps the typed key and bridge token until pagehide across the form and %s', async stage => {
    let keyAttempts = 0
    const editor = triggerEditor()
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/webhooks?installation_id=webhook') {
        return editor.inventory('webhook', 'ops', 'd'.repeat(64))
      }
      if (laneAddonDeclarationSourcePath(input, init) !== null) {
        return jsonResponse(laneAddonDeclarationRelayData({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nrun_id = "ops"\noperator_authority = true\n[binding]\nsources = []\n',
          source_revision: 'a'.repeat(64),
          installation_id: 'webhook',
          enabled: true,
          run_id: 'ops',
          binding: { sources: [] },
          webhook_ports: [],
          validation: { valid: true, messages: [] },
        }))
      }
      if (url === '/api/v1/lane-addons/declaration/edit' && init?.method === 'POST') {
        return editor.edit(init)
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({
          document: {
            file_name: 'webhook.toml',
            source_path: '/cfg/lane-addons/webhook.toml',
            source_text: String(body.source_text),
            source_revision: 'd'.repeat(64),
            installation_id: 'webhook',
            enabled: true,
            run_id: 'ops',
            binding: { sources: [] },
            webhook_ports: [{ id: 'ws-in', direction: 'inbound', port: 'websocket' }],
            validation: { valid: true, messages: [] },
          },
          application: 'pending_reconciliation',
          write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      if (url === '/api/v1/lane-addons/webhook-credentials' && init?.method === 'POST') {
        keyAttempts += 1
        if (keyAttempts === 2) return jsonResponse({ code: 'credential_exists', error: 'conflict' }, 409)
        return jsonResponse({ error: 'temporary keystore lock' }, 503)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${['maker']}
        groups=${[]}
        wirePatch=${{ kind: 'saved', id: 'wh-flow', name: 'Webhook Flow', enabled: true }}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    // Pick WebSocket signal trigger (generates BOTH ephemeralSecret and ephemeralBridgeToken).
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wiz-search'), { target: { value: 'websocket' } })
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-websocket'))
    })

    const secretInput = view.getByTestId('pb-wiz-secret') as HTMLInputElement
    const originalSecret = secretInput.value
    expect(originalSecret.length).toBeGreaterThanOrEqual(32)

    // Dispatch pagehide on Step 2 -> secret cleared immediately.
    await act(async () => {
      window.dispatchEvent(new Event('pagehide'))
    })
    expect((view.getByTestId('pb-wiz-secret') as HTMLInputElement).value).toBe('')

    // Re-pick WebSocket trigger so both fresh secret and fresh bridge token are populated, then finish to Step 3.
    await act(async () => {
      fireEvent.click(Array.from(view.container.querySelectorAll('button')).find((b) =>
        b.textContent?.includes('다른 트리거 고르기'),
      )!)
    })
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wiz-search'), { target: { value: 'websocket' } })
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-websocket'))
    })
    const step3Secret = (view.getByTestId('pb-wiz-secret') as HTMLInputElement).value
    expect(step3Secret.length).toBeGreaterThanOrEqual(32)
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })

    await view.findByTestId('pb-trigger-wizard-done')
    // Reveal both secret and bridge token in the displayed command.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-fill-secret'))
    })
    const filledCmd = view.getByTestId('pb-wiz-command').textContent ?? ''
    expect(filledCmd).toContain(step3Secret)
    const tokenMatch = filledCmd.match(/MASC_SIGNAL_HTTP_TOKEN='([^']+)'/)
    expect(tokenMatch).not.toBeNull()
    const bridgeToken = tokenMatch![1]!
    expect(bridgeToken).not.toBe('<로컬-토큰>')
    const retry = view.getByRole('button', { name: '서명 키 다시 저장' })
    if (stage === 'conflict') {
      await act(async () => { fireEvent.click(retry) })
      expect(view.getByRole('button', { name: '이 키로 교체하고 이어가기' })).toBeTruthy()
      expect(view.getByTestId('pb-wiz-command').textContent).toContain(step3Secret)
      expect(view.getByTestId('pb-wiz-command').textContent).toContain(bridgeToken)
      expect(view.queryByTestId('pb-wiz-test-poke')).toBeNull()
    }

    // Dispatch pagehide on Step 3 -> wipes secret + bridge token, restores placeholders, removes retry button.
    await act(async () => {
      window.dispatchEvent(new Event('pagehide'))
    })
    const wipedCmd = view.getByTestId('pb-wiz-command').textContent ?? ''
    expect(wipedCmd).not.toContain(step3Secret)
    expect(wipedCmd).not.toContain(bridgeToken)
    expect(wipedCmd).toContain("'<저장한-키>'")
    expect(wipedCmd).toContain("'<로컬-토큰>'")
    expect(view.queryByTestId('pb-wiz-clear-secret')).toBeNull()
    expect(view.queryByTestId('pb-wiz-fill-secret')).toBeNull()
    expect(view.queryByRole('button', { name: /서명 키 다시 저장|이 키로 교체하고 이어가기/ })).toBeNull()
    expect(keyAttempts).toBe(stage === 'conflict' ? 2 : 1)
  })

  it.each(['success', 'first', 'activate', 'replace', 'signal', 'too-large', 'correct-key'])('checks the selected declaration through the wizard (%s)', async conflict => {
    const provisionedKeys: string[] = []
    const keyConditions: unknown[] = []
    const submittedPorts: string[] = []
    const editor = triggerEditor()
    const baseDoc = {
      file_name: 'webhook.toml',
      source_path: multiPortWebhookDecl.sourcePath,
      source_revision: multiPortWebhookDecl.sourceRevision,
      source_text: 'id = "webhook"\nrun_id = "ops"\nmanifest_path = "packages/webhook-0.1.0/lane.toml"\nenabled = true\noperator_authority = true\n',
      installation_id: 'webhook',
      enabled: true,
      run_id: 'ops',
      binding: { sources: [] },
      validation: { valid: true, messages: [] },
      webhook_ports: [],
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      if (laneAddonDeclarationSourcePath(input, init) !== null) {
        return jsonResponse(laneAddonDeclarationRelayData(submittedPorts.length
          ? { ...baseDoc, source_revision: conflict === 'activate' ? 'rev-3' : 'rev-2' } : baseDoc))
      }
      if (method === 'POST' && url.includes('/api/v1/lane-addons/declaration/edit')) {
        const { change } = JSON.parse(String(init?.body))
        if (change.kind === 'add_webhook') submittedPorts.push(change.fields.output_id)
        return editor.edit(init)
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/declaration')) {
        return jsonResponse({
          document: { ...baseDoc, source_text: JSON.parse(String(init?.body)).source_text, webhook_ports: editor.ports, source_revision: 'rev-2' },
          application: 'pending_reconciliation',
          write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/webhook-credentials')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as {
          key: string
          create_only?: boolean
          expected_source_revision: string
          installation_id: string
          binding_id: string
        }
        keyConditions.push(body.create_only)
        provisionedKeys.push(`${body.expected_source_revision}:${body.key}`)
        if (conflict === 'too-large' || (conflict === 'correct-key' && provisionedKeys.length === 2)) {
          return jsonResponse({ error: 'too large' }, 413)
        }
        if (conflict === 'first' || conflict === 'signal' || (conflict === 'replace' && provisionedKeys.length > 1)) {
          return jsonResponse({ error: 'webhook declaration changed' }, 409)
        }
        return jsonResponse({
          state: 'provisioned',
          installation_id: body.installation_id,
          binding_id: body.binding_id,
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const wired: Array<{ fromJack: string; toJack: string }> = []
    const onRefresh = vi.fn()
    const onSignalConfigured = vi.fn()
    const onActivatePatch = vi.fn(async () => ({ ok: true as const, patchName: 'ops-flow', patchEnabled: true }))
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        preferredInstallationId="webhook"
        preferredKeeper="bob"
        keepers=${['alice', 'bob']}
        groups=${[]}
        activePatchName="ops-flow"
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${onRefresh} onSignalConfigured=${onSignalConfigured}
        onWireCable=${async (fromJack: string, toJack: string) => {
          wired.push({ fromJack, toJack })
          return { state: 'saved', patchName: 'ops-flow', patchEnabled: false, fromJack, toJack }
        }}
        onActivatePatch=${onActivatePatch}
      />
    `)

    // Step 1 pre-selects preferredKeeper ("bob") and keeps a manual override when user switches target.
    expect(view.getByTestId('pb-wiz-quick-target-keeper-bob').getAttribute('aria-checked')).toBe('true')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-target-keeper-alice')) })
    expect(view.getByTestId('pb-wiz-quick-target-keeper-alice').getAttribute('aria-checked')).toBe('true')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-target-keeper-bob')) })
    expect(view.getByTestId('pb-wiz-quick-target-keeper-bob').getAttribute('aria-checked')).toBe('true')
    const quickBtn = view.getByTestId('pb-wiz-quick-wh-github')
    expect(quickBtn.textContent).toContain('@bob')

    // Click 1 inside wizard -> skips Step 2 and finishes in Step 3 wired directly to @bob.
    if (conflict === 'signal') {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
      await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    } else await act(async () => { fireEvent.click(quickBtn) })
    if (conflict === 'first' || conflict === 'signal' || conflict === 'too-large') {
      await waitFor(() => expect(onRefresh).toHaveBeenCalledTimes(1))
      expect(provisionedKeys).toHaveLength(1)
      expect(wired).toHaveLength(0)
      expect(onSignalConfigured).not.toHaveBeenCalled()
      expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
      expect(view.container.textContent).toContain(conflict === 'too-large' ? '키 길이' : '연결 설정이나 권한이 바뀌었습니다')
      return
    }
    await view.findByTestId('pb-trigger-wizard-done')
    // The existing GitHub output belongs to another binding. Both the
    // edited declaration and the new cable must use the same free port.
    expect(submittedPorts).toEqual(['github_event_2'])
    expect(wired).toEqual([
      { fromJack: 'addon:ops/webhook.out.github_event_2', toJack: 'keeper:bob.in.inbox' },
    ])
    expect(provisionedKeys).toHaveLength(1)

    // Wire banner offers 1-click patch activation because patchEnabled was false.
    expect(view.getByTestId('pb-wiz-wire-status').getAttribute('data-tone')).toBe('warn')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-activate-patch')) })
    if (conflict === 'activate') {
      expect(onActivatePatch).not.toHaveBeenCalled()
      expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
      return
    }
    expect(onActivatePatch).toHaveBeenCalledTimes(1)
    expect(view.getByTestId('pb-wiz-wire-status').getAttribute('data-tone')).toBe('ok')

    // Inline external secret replace updates key against the same sourceRevision.
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-replace-secret-toggle')) })
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wiz-replace-secret-input'), { target: { value: 'gh_vendor_secret_123456' } })
    })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-wiz-replace-secret-form')) })
    expect(provisionedKeys).toHaveLength(2)
    expect(keyConditions).toEqual([true, undefined])
    expect(provisionedKeys[1]).toBe('rev-2:gh_vendor_secret_123456')
    if (conflict === 'replace') {
      expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
      expect(view.container.textContent).not.toContain('gh_vendor_secret_123456')
    } else if (conflict === 'correct-key') {
      expect(view.container.textContent).toContain('키 길이')
      fireEvent.input(view.getByTestId('pb-wiz-replace-secret-input'), { target: { value: 'new-corrected-key' } })
      await act(async () => { fireEvent.submit(view.getByTestId('pb-wiz-replace-secret-form')) })
      expect(provisionedKeys[2]).toBe('rev-2:new-corrected-key')
      expect(view.container.textContent).not.toContain('키 길이')
      expect(wired).toHaveLength(1)
    }
  })

  it.each([
    { choice: 'wh-apps-script', bindingId: 'google-apps-script', handler: 'function checkNewMail()' },
    { choice: 'wh-google-forms', bindingId: 'google-forms', handler: 'function onFormAnswered(e)' },
    { choice: 'wh-google-calendar', bindingId: 'google-calendar', handler: 'installCalendarEvents' },
  ])('ends a quick $choice connection with its own code to paste, holding the new token only when asked', async ({ choice, bindingId, handler }) => {
    const provisionedKeys: string[] = []
    const editor = triggerEditor()
    const baseDoc = {
      file_name: 'webhook.toml',
      source_path: multiPortWebhookDecl.sourcePath,
      source_revision: multiPortWebhookDecl.sourceRevision,
      source_text: 'id = "webhook"\nrun_id = "ops"\nmanifest_path = "packages/webhook-0.1.0/lane.toml"\nenabled = true\noperator_authority = true\n',
      installation_id: 'webhook',
      enabled: true,
      run_id: 'ops',
      binding: { sources: [] },
      validation: { valid: true, messages: [] },
      webhook_ports: [],
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      if (laneAddonDeclarationSourcePath(input, init) !== null) return jsonResponse(laneAddonDeclarationRelayData(baseDoc))
      if (method === 'POST' && url.includes('/api/v1/lane-addons/declaration/edit')) {
        return editor.edit(init)
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/declaration')) {
        return jsonResponse({
          document: { ...baseDoc, source_text: JSON.parse(String(init?.body)).source_text, webhook_ports: editor.ports, source_revision: 'rev-2' },
          application: 'pending_reconciliation',
          write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/webhook-credentials')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as { key: string; installation_id: string; binding_id: string }
        provisionedKeys.push(body.key)
        return jsonResponse({ state: 'provisioned', installation_id: body.installation_id, binding_id: body.binding_id })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        preferredInstallationId="webhook"
        preferredKeeper="bob"
        keepers=${['bob']}
        groups=${[]}
        activePatchName="ops-flow"
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
        onWireCable=${async (fromJack: string, toJack: string) =>
          ({ state: 'saved', patchName: 'ops-flow', patchEnabled: true, fromJack, toJack })}
        onActivatePatch=${vi.fn()}
      />
    `)
    await act(async () => { fireEvent.click(view.getByTestId(`pb-wiz-quick-${choice}`)) })
    await view.findByTestId('pb-trigger-wizard-done')
    expect(provisionedKeys).toHaveLength(1)
    const code = () => view.getByTestId('pb-wiz-command').textContent ?? ''
    if (choice === 'wh-google-calendar') {
      expect(view.queryByTestId('pb-wiz-fill-secret')).toBeNull()
      const manifest = view.getByTestId('pb-wiz-calendar-manifest').textContent ?? ''
      expect(JSON.parse(manifest)).toMatchObject({
        runtimeVersion: 'V8', dependencies: { enabledAdvancedServices: [{ serviceId: 'calendar', version: 'v3' }] },
      })
      const copied: string[] = []
      const original = Object.getOwnPropertyDescriptor(navigator, 'clipboard')
      Object.defineProperty(navigator, 'clipboard', { configurable: true, value: {
        writeText: async (text: string) => { copied.push(text) },
      } })
      try {
        await act(async () => { fireEvent.click(view.getByRole('button', { name: '설정 복사' })) })
        await act(async () => { fireEvent.click(view.getByRole('button', { name: '코드 복사' })) })
      } finally {
        if (original) Object.defineProperty(navigator, 'clipboard', original)
        else Reflect.deleteProperty(navigator, 'clipboard')
      }
      expect(copied).toEqual([manifest, code()])
      for (const file of copied) expect(file).not.toContain(provisionedKeys[0])
      const exported = new Function(`${copied[1]}\nreturn { endpoint: MASC_URL, install: installCalendarEvents }`)() as {
        endpoint: string; install: () => void
      }
      expect(new URL(exported.endpoint).pathname).toBe(`/api/v1/lane-webhooks/webhook/${bindingId}`)
      expect(typeof exported.install).toBe('function')
      return
    }
    expect(view.getByText('Apps Script에 붙여 넣을 코드')).not.toBeNull()
    expect(code()).toContain(handler)
    expect(code()).toContain(`/api/v1/lane-webhooks/webhook/${bindingId}`)
    expect(code()).toContain('<저장한-토큰>')
    expect(code()).not.toContain(provisionedKeys[0])
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-fill-secret')) })
    expect(code()).toContain(JSON.stringify(provisionedKeys[0]))
  })

  it('hides redundant signing-key input for URL-token outbound webhooks (Discord) and auto-opens secret replace for Stripe inbound', async () => {
    const editor = triggerEditor()
    const baseDoc = {
      file_name: 'webhook.toml',
      source_path: multiPortWebhookDecl.sourcePath,
      source_revision: multiPortWebhookDecl.sourceRevision,
      source_text: 'id = "webhook"\nrun_id = "ops"\nmanifest_path = "packages/webhook-0.1.0/lane.toml"\nenabled = true\noperator_authority = true\n',
      installation_id: 'webhook',
      enabled: true,
      run_id: 'ops',
      binding: { sources: [] },
      validation: { valid: true, messages: [] },
      webhook_ports: [],
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      if (laneAddonDeclarationSourcePath(input, init) !== null) {
        return jsonResponse(laneAddonDeclarationRelayData(baseDoc))
      }
      if (method === 'POST' && url.includes('/api/v1/lane-addons/declaration/edit')) {
        return editor.edit(init)
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/declaration')) {
        return jsonResponse({
          document: { ...baseDoc, source_text: JSON.parse(String(init?.body)).source_text, webhook_ports: editor.ports, source_revision: 'rev-2' },
          application: 'pending_reconciliation',
          write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null },
        })
      }
      if (method === 'POST' && url.endsWith('/api/v1/lane-addons/webhook-credentials')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as {
          installation_id: string
          binding_id: string
        }
        return jsonResponse({
          state: 'provisioned',
          installation_id: body.installation_id,
          binding_id: body.binding_id,
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        preferredInstallationId="webhook"
        keepers=${['alice']}
        groups=${[]}
        activePatchName="ops-flow"
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
        onWireCable=${async (fromJack: string, toJack: string) => ({ state: 'saved', patchName: 'ops-flow', patchEnabled: true, fromJack, toJack })}
      />
    `)

    // Discord outbound hides pb-wiz-secret from Step 2 main body and connects with only the URL.
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-wh-discord')) })
    expect(view.queryByTestId('pb-wiz-secret')).toBeNull()
    expect(view.getByTestId('pb-wiz-url-token-note')).not.toBeNull()
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wiz-destination'), { target: { value: 'https://discord.com/api/webhooks/123456/tok' } })
    })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    await view.findByTestId('pb-trigger-wizard-done')
    expect(view.queryByTestId('pb-wiz-clear-secret')).toBeNull()

    // Reset and quick-connect Stripe inbound -> Step 3 auto-opens external Signing Secret replace form.
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-add-another')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-stripe')) })
    await view.findByTestId('pb-wiz-replace-secret-form')
    expect(view.queryByText('키 복사')).toBeNull()
    expect(view.getByTestId('pb-trigger-wizard-done').textContent).toContain('발급된 키 등록 필요')
    await act(async () => { fireEvent.input(view.getByTestId('pb-wiz-replace-secret-input'), { target: { value: 'whsec_fixture' } }) })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-wiz-replace-secret-form')) })
    expect((await view.findByTestId('pb-trigger-wizard-done')).textContent).not.toContain('발급된 키 등록 필요')

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-add-another')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook')) })
    fireEvent.click(view.getByTestId('pb-wiz-choice-wh-vercel'))
    const setup = view.getByTestId('pb-trigger-wizard-step2')
    expect(setup.textContent).toContain('X-Vercel-Signature')
    fireEvent.input(view.getByLabelText('서명 키'), { target: { value: 'vendor-fixture-only' } })
    await act(async () => { fireEvent.submit(setup) })
    expect((await view.findByTestId('pb-trigger-wizard-done')).textContent).not.toContain('발급된 키 등록 필요')
    expect(view.queryByTestId('pb-wiz-replace-secret-form')).toBeNull()

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-add-another')) })
    fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook'))
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-hmac')) })
    await view.findByTestId('pb-wiz-replace-secret-form')
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-add-another')) })
    fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook'))
    fireEvent.click(view.getByTestId('pb-wiz-choice-wh-hmac'))
    const key = view.getByTestId('pb-wiz-secret') as HTMLInputElement
    fireEvent.input(key, { target: { value: 'sender-secret-fixture' } })
    fireEvent.click(view.getByTestId('pb-wiz-custom-sender'))
    expect(key.value).not.toBe('sender-secret-fixture')
    expect(key.type).toBe('password')
    fireEvent.input(key, { target: { value: 'custom-secret-fixture' } })
    fireEvent.click(view.getByTestId('pb-wiz-custom-sender'))
    expect(key.value).not.toBe('custom-secret-fixture')
    fireEvent.click(view.getByTestId('pb-wiz-custom-sender'))
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    expect((await view.findByTestId('pb-trigger-wizard-done')).textContent).not.toContain('발급된 키 등록 필요')
    expect(view.queryByTestId('pb-wiz-replace-secret-form')).toBeNull()

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-add-another')) })
    fireEvent.click(view.getByTestId('pb-wiz-cat-http_webhook'))
    fireEvent.click(view.getByTestId('pb-wiz-choice-wh-hmac'))
    fireEvent.input(view.getByTestId('pb-wiz-secret'), { target: { value: 'provider-key-inbound' } })
    fireEvent.click(view.getByTestId('pb-wiz-dir-outbound'))
    expect((view.getByTestId('pb-wiz-secret') as HTMLInputElement).value).not.toBe('provider-key-inbound')
    fireEvent.input(view.getByTestId('pb-wiz-destination'), { target: { value: 'https://example.test/events' } })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    const sent = (await view.findByTestId('pb-trigger-wizard-done')).textContent
    expect(sent).toContain('X-Delivery-Id')
    expect(sent).not.toContain('Shopify')
  })
})
