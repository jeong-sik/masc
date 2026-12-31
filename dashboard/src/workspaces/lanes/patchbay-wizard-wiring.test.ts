// @vitest-environment jsdom
import { act, fireEvent, render } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { bumpSessionEpoch } from '../../core/auth'
import * as observer from '../../core/observer'
import type { ObserverListener } from '../../core/observer'
import { ok, type Result } from '../../lib/result'
import type { ApiError } from '../../core/transport'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import {
  laneAddonDeclarationRelayData,
  laneAddonDeclarationSourcePath,
} from '../../test-support/lane-addons-graphql'
import { PatchbayRack } from './patchbay-rack'
import { PatchbayTriggerWizard } from './patchbay-trigger-wizard'
import {
  jsonResponse,
  makeStubTransport,
  multiPortWebhookDecl,
  savedUdpInventory,
  setUpWebhooks,
  snapshotWithWebhook,
} from './patchbay-webhooks.test-fixture'

describe('the cable that the wizard plugs in', () => {
  setUpWebhooks()

  it.each(['saved', 'rollback', 'deleted', 'draft', 'conflict'])('checks the first inventory after PatchbayRack saves and wires a trigger (%s)', async savedState => {
    const savedRevisions: string[] = []
    const provisionedBodies: Record<string, unknown>[] = []
    const pokeBodies: Record<string, unknown>[] = []
    const freshRevision = 'c'.repeat(64)

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/webhooks') {
        if (savedState === 'deleted') return jsonResponse({ complete: true, declarations: [] })
        return savedUdpInventory(savedState === 'rollback' ? multiPortWebhookDecl.sourceRevision : freshRevision)
      }
      if (laneAddonDeclarationSourcePath(input, init) !== null) {
        return jsonResponse(laneAddonDeclarationRelayData({
          file_name: 'webhook.toml',
          source_path: '/cfg/lane-addons/webhook.toml',
          source_text: 'id = "webhook"\nrun_id = "ops"\noperator_authority = true\n[binding]\nsources = []\n',
          source_revision: savedRevisions.length ? freshRevision : 'a'.repeat(64),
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
        savedRevisions.push(String(body.expected_source_revision))
        return jsonResponse({
          document: {
            file_name: 'webhook.toml',
            source_path: '/cfg/lane-addons/webhook.toml',
            source_text: String(body.source_text),
            source_revision: freshRevision,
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
        provisionedBodies.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        return jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'udp-in' })
      }
      if (url === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        pokeBodies.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        if (pokeBodies.length > 1) return jsonResponse({ error: 'offline' }, 503)
        return jsonResponse({ event_id: 'webhook:' + 'd'.repeat(64), state: 'retained', offered: true }, 202)
      }
      if (url === `/api/v1/lane-webhook-receipts/${encodeURIComponent('webhook:' + 'd'.repeat(64))}`) {
        return jsonResponse({
          event_id: 'webhook:' + 'd'.repeat(64),
          delivery_id: null,
          test_signal: true,
          protocol: 'masc_v1',
          run_id: 'ops',
          installation_id: 'webhook',
          binding_id: 'udp-in',
          output_id: 'udp',
          body_sha256: 'e'.repeat(64),
          payload: { source: 'patchbay_trigger_wizard', trigger: 'sig-udp' },
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const savedTomls: string[] = []
    const transport: PatchbayTransport = {
      ...makeStubTransport(),
      savePatch: vi.fn(async (id: string, toml: string) => {
        savedTomls.push(toml)
        if (savedState === 'conflict') return ok({ kind: 'revision_conflict' as const, id })
        return ok({
          kind: 'saved' as const,
          patch: {
            ...snapshotWithWebhook.patches[0]!,
            id,
            toml,
            revision: 'connected',
            enabled: savedState !== 'draft' || savedTomls.length > 1,
            cables: [{
              id: 'cable',
              fromJack: 'addon:ops/webhook.out.udp',
              toJack: 'keeper:maker.in.inbox',
              wake: 'NOW' as const,
              whenFilter: 'any',
              excludeActor: false,
              gate: null,
              lastSubjectKey: null,
              lastFiredAt: null,
            }],
          },
        })
      }),
    }

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${transport}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)

    if (savedState === 'draft' || savedState === 'conflict') {
      await act(async () => { fireEvent.click(view.getByTestId('patchbay-toggle-enabled')) })
    }
    // Toolbar button opens directly into the 3-step Wizard.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-webhooks-btn'))
    })
    expect(view.getByTestId('pb-trigger-wizard')).not.toBeNull()

    // Step 1: Search & choose UDP trigger.
    await act(async () => {
      fireEvent.input(view.getByTestId('pb-wiz-search'), { target: { value: 'udp' } })
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })

    // Step 2: Keeper @maker is pre-selected and route preview is shown.
    expect(view.getByTestId('pb-trigger-wizard-step2')).not.toBeNull()
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:ops/webhook.out.udp')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('keeper:maker.in.inbox')
    const generatedKey = (view.getByTestId('pb-wiz-secret') as HTMLInputElement).value
    expect(generatedKey.length).toBeGreaterThanOrEqual(32)

    // Submit 1-click orchestrator.
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })

    // A new read after rollback or deletion returns to the catalog and
    // drops the key. The completion screen need not be painted at all.
    if (savedState === 'rollback' || savedState === 'deleted') {
      await view.findByText(/연결 설정이나 권한이 바뀌었습니다/)
    } else {
      await view.findByTestId('pb-trigger-wizard-done')
    }
    // Verify all 4 real backend steps executed with fresh sourceRevision and real Patchbay TOML cable.
    expect(savedRevisions).toEqual(['a'.repeat(64)])
    expect(provisionedBodies).toHaveLength(1)
    expect(provisionedBodies[0]?.expected_source_revision).toBe(freshRevision)
    expect(provisionedBodies[0]?.key).toBe(generatedKey)
    const versions = () => vi.mocked(transport.savePatch).mock.calls.map(call => call[3])
    if (savedState === 'draft' || savedState === 'conflict') {
      expect(versions()).toEqual([])
      await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-save-draft-patch')) })
      if (savedState === 'conflict') {
        expect(versions()).toEqual(['webhook-base'])
        await view.findByTestId('pb-revision-conflict')
        const retry = view.queryByTestId('pb-wiz-save-draft-patch')
        if (retry) await act(async () => { fireEvent.click(retry) })
        expect(versions()).toEqual(['webhook-base'])
        expect(view.queryByTestId('patchbay-save-btn')).toBeNull()
        return
      }
      expect(view.queryByTestId('pb-wiz-patch-action-error')?.textContent).toBeUndefined()
      expect(versions()).toEqual(['webhook-base'])
      await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-activate-patch')) })
      expect(versions()).toEqual(['webhook-base', 'connected'])
      return
    }
    expect(versions()).toEqual(['webhook-base'])
    expect(savedTomls).toHaveLength(1)
    expect(savedTomls[0]).toContain('from = "addon:ops/webhook.out.udp"')
    expect(savedTomls[0]).toContain('to = "keeper:maker.in.inbox"')

    if (savedState !== 'saved') {
      expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
      expect(view.queryByTestId('pb-wiz-fill-secret')).toBeNull()
      expect(view.container.textContent).toContain('연결 설정이나 권한이 바뀌었습니다')
      expect(pokeBodies).toHaveLength(0)
      return
    }

    // Step 3: Completion banner, safe placeholder default, opt-in secret fill, instant poke, and wipe.
    expect(view.getByTestId('pb-trigger-wizard-done')).not.toBeNull()
    expect(view.getByTestId('pb-wiz-wire-status').textContent).toContain('자동 연결 및 저장 완료')
    expect(view.getByTestId('pb-wiz-command').textContent).toContain("'<저장한-키>'")
    expect(view.getByTestId('pb-wiz-command').textContent).not.toContain(generatedKey)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-fill-secret'))
    })
    expect(view.getByTestId('pb-wiz-command').textContent).toContain(generatedKey)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-test-poke'))
    })
    expect(pokeBodies).toHaveLength(1)
    expect(pokeBodies[0]?.installation_id).toBe('webhook')
    expect(pokeBodies[0]?.binding_id).toBe('udp-in')
    expect(pokeBodies[0]?.expected_source_revision).toBe(freshRevision)
    expect(view.getByTestId('pb-wiz-poke-receipt').textContent).toContain('webhook:' + 'd'.repeat(64))

    // Inline receipt payload inspection right inside Wizard Step 3.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-inspect-poke-receipt'))
    })
    expect(view.getByTestId('pb-wiz-poke-evidence').textContent).toContain('"trigger": "sig-udp"')
    expect(view.getByTestId('pb-wiz-poke-evidence').textContent).toContain('out.udp')
    expect(view.container.querySelector('.pb-wiz-wire-svg [data-activity]')).toBeNull()
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-test-poke')) })
    expect(pokeBodies).toHaveLength(2)
    expect(view.queryByTestId('pb-wiz-poke-receipt')).toBeNull()
    expect(view.queryByTestId('pb-wiz-poke-evidence')).toBeNull()

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-clear-secret'))
    })
    expect(view.getByTestId('pb-wiz-command').textContent).toContain("'<저장한-키>'")
    expect(view.getByTestId('pb-wiz-command').textContent).not.toContain(generatedKey)
  })

  it('resets PatchbayTriggerWizard to Step 1, rejects Step 3 retry/poke synchronously, and closes PatchbayRack drawer on sessionEpoch bump', async () => {
    const pokeCalls: unknown[] = []
    const retryKeyCalls: unknown[] = []
    let keyAttempt = 0
    let failKeyOnce = false

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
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
            source_revision: 'e'.repeat(64),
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
        keyAttempt += 1
        if (failKeyOnce && keyAttempt === 1) {
          return jsonResponse({ error: 'temporary lock' }, 503)
        }
        retryKeyCalls.push(JSON.parse(String(init.body)))
        return jsonResponse({ state: 'provisioned', installation_id: 'webhook', binding_id: 'udp-in' })
      }
      if (url === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        pokeCalls.push(JSON.parse(String(init.body)))
        return jsonResponse({ event_id: 'evt-1', state: 'retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    // 1) Step 3 with provisioned key: sessionEpoch bump rejects synchronous poke click and resets to Step 1.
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

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
    })
    const pokeBtn = await view.findByTestId('pb-wiz-test-poke')

    await act(async () => {
      bumpSessionEpoch()
      // Even if a click races synchronously before React unmounts Step 3, createdEpoch guard rejects it.
      fireEvent.click(pokeBtn)
    })
    expect(pokeCalls).toHaveLength(0)
    expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
    expect(view.queryByTestId('pb-trigger-wizard')).not.toBeNull()
    view.unmount()

    // 2) Step 3 with failed key provision: sessionEpoch bump rejects synchronous retry click and resets to Step 1.
    failKeyOnce = true
    keyAttempt = 0
    retryKeyCalls.length = 0
    const retryView = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${['maker']}
        groups=${[]}
        wirePatch=${{ kind: 'saved', id: 'wh-flow', name: 'Webhook Flow', enabled: true }}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)
    await act(async () => {
      fireEvent.click(retryView.getByTestId('pb-wiz-choice-sig-udp'))
    })
    await act(async () => {
      fireEvent.submit(retryView.getByTestId('pb-trigger-wizard-step2'))
    })
    await retryView.findByTestId('pb-trigger-wizard-done')
    const retryBtn = Array.from(retryView.container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('서명 키 다시 저장'),
    )
    expect(retryBtn).toBeDefined()

    await act(async () => {
      bumpSessionEpoch()
      fireEvent.click(retryBtn!)
    })
    expect(retryKeyCalls).toHaveLength(0)
    expect(retryView.queryByTestId('pb-trigger-wizard-done')).toBeNull()
    expect(retryView.queryByTestId('pb-trigger-wizard')).not.toBeNull()
    retryView.unmount()

    // 3) PatchbayRack closes webhookDrawerOpen when sessionEpoch advances.
    const rackView = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)
    await act(async () => {
      fireEvent.click(rackView.getByTestId('pb-webhooks-btn'))
    })
    expect(rackView.queryByTestId('patchbay-webhooks-drawer')).not.toBeNull()

    await act(async () => {
      bumpSessionEpoch()
    })
    expect(rackView.queryByTestId('patchbay-webhooks-drawer')).toBeNull()
  })

  it('cancels stale live rereads and holds draft sync during handleWizardWireCable so draft sync and cable selection never drop', async () => {
    const frameListeners = new Set<ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      frameListeners.add(listener)
      return () => { frameListeners.delete(listener) }
    })
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation(() => () => {})
    vi.spyOn(observer, 'subscribeObserverResync').mockImplementation(() => () => {})
    vi.spyOn(observer, 'markViewSynced').mockImplementation(() => {})

    const emitPatchbayChange = () => {
      for (const listener of frameListeners) {
        listener({
          id: 'obs-1',
          event: 'message',
          raw: '{}',
          data: { type: 'workspace_dataset_changed', dataset: 'patchbay' },
        })
      }
    }

    const freshRevision = 'f'.repeat(64)
    let savedPatchOnServer = snapshotWithWebhook.patches[0]!
    const loadSignals: AbortSignal[] = []
    const pendingLoads: Array<(snap: PatchbaySnapshot) => void> = []
    let resolveSavePatch: (() => void) | null = null
    let savePatchStartedResolve: (() => void) | null = null
    const savePatchStarted = new Promise<void>((resolve) => {
      savePatchStartedResolve = resolve
    })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/webhooks') return savedUdpInventory(freshRevision)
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
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        return jsonResponse({ source_text: `${String(body.source_text)}\n[[webhooks]]\nid = "udp-in"\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        // Simulate server emitting workspace_dataset_changed after declaration save, before savePatch begins.
        emitPatchbayChange()
        return jsonResponse({
          document: {
            file_name: 'webhook.toml',
            source_path: '/cfg/lane-addons/webhook.toml',
            source_text: String(body.source_text),
            source_revision: freshRevision,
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

    const transport: PatchbayTransport = {
      ...makeStubTransport(),
      loadSnapshot: vi.fn((signal: AbortSignal) => {
        loadSignals.push(signal)
        return new Promise<Result<PatchbaySnapshot, ApiError>>((resolve) => {
          pendingLoads.push((snap) => resolve(ok(snap)))
        })
      }),
      savePatch: vi.fn(async (id: string, toml: string) => {
        savePatchStartedResolve?.()
        await new Promise<void>((resolve) => {
          resolveSavePatch = resolve
        })
        savedPatchOnServer = {
          ...snapshotWithWebhook.patches[0]!,
          id,
          toml,
          cables: [{
            id: 'cable-1',
            fromJack: 'addon:ops/webhook.out.udp',
            toJack: 'keeper:maker.in.inbox',
            wake: 'NOW' as const,
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
            lastSubjectKey: null,
            lastFiredAt: null,
          }],
        }
        return ok({ kind: 'saved' as const, patch: savedPatchOnServer })
      }),
    }

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${transport}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-webhooks-btn'))
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-sig-udp'))
    })

    // Start wizard submit; wait until handleWizardWireCable enters savePatch.
    await act(async () => {
      fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2'))
      await savePatchStarted
    })

    // 1) The pre-save reread triggered by declaration save was aborted by rereads.cancelPending().
    expect(loadSignals.length).toBeGreaterThanOrEqual(1)
    expect(loadSignals[0]!.aborted).toBe(true)

    // 2) While savePatch is in flight, another observer reread arrives and resolves with the stale pre-save snapshot.
    await act(async () => {
      emitPatchbayChange()
    })
    const midSaveLoadIdx = pendingLoads.length - 1
    expect(midSaveLoadIdx).toBeGreaterThanOrEqual(1)
    await act(async () => {
      pendingLoads[midSaveLoadIdx]!(snapshotWithWebhook)
    })

    // 3) Finish savePatch; resolve the post-save onRefreshAll reread with the updated server snapshot.
    await act(async () => {
      resolveSavePatch?.()
    })
    await vi.waitFor(() => {
      expect(view.queryByTestId('pb-trigger-wizard-done')).not.toBeNull()
    })
    // Resolve any trailing post-save reread with the saved server patch.
    await act(async () => {
      const last = pendingLoads[pendingLoads.length - 1]
      last?.({ ...snapshotWithWebhook, patches: [savedPatchOnServer] })
    })

    expect(view.getByTestId('pb-wiz-wire-status').textContent).toContain('자동 연결 및 저장 완료')
    // Draft sync and cable selection succeeded (Bar2 cable strip is active for the newly wired cable).
    expect(view.queryByTestId('patchbay-cable-strip')).not.toBeNull()
    expect(view.getByTestId('patchbay-cable-strip').textContent).toContain('maker')
  })
})
