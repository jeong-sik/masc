// @vitest-environment jsdom
import { act, createEvent, fireEvent, render } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { bumpSessionEpoch } from '../../core/auth'
import { ok } from '../../lib/result'
import type { WebhookDeclarationInventory } from '../runtime/addon-webhooks'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { defaultPatchbayTransport, type PatchbayTransport } from '../../patchbay/patchbay-relay'
import { shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
import { PatchbayRack } from './patchbay-rack'
import { PULSE_HOP_DURATION_MS } from './patchbay-signal-flow'
import {
  laneAddonDeclarationRelayData,
  laneAddonDeclarationSourcePath,
} from '../../test-support/lane-addons-graphql'
import {
  jsonResponse,
  makeStubTransport,
  multiPortWebhookDecl,
  savedUdpInventory,
  setUpWebhooks,
  snapshotWithWebhook,
} from './patchbay-webhooks.test-fixture'

describe('webhooks on the rack', () => {
  setUpWebhooks()

  it('renders first-class Webhook card with protocol labels, hides in.refresh, and opens inline drawer', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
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
          webhook_ports: [
            { id: 'gh-pr', direction: 'inbound', port: 'github_event' },
            { id: 'slack-out', direction: 'outbound', port: 'notify_slack' },
          ],
          validation: { valid: true, messages: [] },
        }))
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)

    const card = view.getByTestId('pb-mod-addon-ops-webhook')
    expect(card.textContent).toContain('Webhook')
    expect(card.textContent).toContain('키 점검 1')
    expect(card.textContent).toContain('GitHub')
    expect(card.textContent).toContain('Slack')
    // Pure webhook card hides useless in.refresh when unwired.
    expect(card.textContent).not.toContain('새로고침')
    expect(card.textContent).toContain('수신: github_event · GitHub')
    expect(card.textContent).toContain('발신: notify_slack · Slack')

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-webhook-manage-webhook'))
    })

    const drawer = view.getByTestId('patchbay-webhooks-drawer')
    expect(drawer.textContent).toContain('Vercel')
    expect(drawer.textContent).toContain('gh-pr')
    expect(drawer.textContent).toContain('slack-out')
  })

  it.each(['replace', 'remove', 'unchanged'])('confirms only the binding still shown after an inventory refresh (%s)', async mode => {
    const calls: Record<string, unknown>[] = []
    let revision = 'a'.repeat(64)
    let port = 'udp'
    let present = true
    let reads = 0
    vi.spyOn(defaultPatchbayTransport, 'loadSnapshot').mockResolvedValue(ok(snapshotWithWebhook))
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/webhooks')) {
        reads++
        return present ? savedUdpInventory(revision, port) : jsonResponse({ complete: true, declarations: [] })
      }
      if (url === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        calls.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        return jsonResponse({ event_id: 'example', state: 'retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch
    const rack = (token: number) => html`<${PatchbayRack} isAdmin=${true} canWrite=${true}
      initialSnapshot=${snapshotWithWebhook} refreshToken=${token} />`
    const view = render(rack(1))
    const id = 'pb-canvas-poke-webhook-udp-in'
    const initial = await view.findByTestId(id)
    const press = async (button: HTMLElement) => act(async () => { fireEvent.click(button, { detail: 1 }) })
    await press(initial)
    expect(calls).toHaveLength(0)
    expect(document.activeElement).toBe(initial)
    if (mode === 'remove') {
      present = false
      await act(async () => view.rerender(rack(2)))
      await vi.waitFor(() => expect(view.queryByTestId(id)).toBeNull())
      present = true
    }
    if (mode === 'replace') {
      revision = 'b'.repeat(64)
      port = 'midi'
    }
    await act(async () => view.rerender(rack(3)))
    await vi.waitFor(() => expect(reads).toBe(mode === 'remove' ? 3 : 2))
    const current = await view.findByTestId(id)
    expect(current.title).toContain('out.' + port)
    await press(current)
    if (mode !== 'unchanged') {
      expect(calls).toHaveLength(0)
      await press(current)
    }
    expect(calls).toHaveLength(1)
    expect(calls[0]).toMatchObject({ expected_source_revision: revision })
  })

  it('pokes a ready inbound webhook from the Patchbay canvas strip card on the second press', async () => {
    const pokeCalls: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        pokeCalls.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        return jsonResponse({ event_id: 'evt-canvas-1', state: 'retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)

    const pokeBtn = view.getByTestId('pb-canvas-poke-webhook-gh-pr')
    expect(pokeBtn.textContent).toContain('테스트 신호 보내기')
    await act(async () => {
      fireEvent.click(pokeBtn)
    })
    // The first press only arms the signal, and holds focus so leaving the button can disarm it.
    expect(pokeCalls).toHaveLength(0)
    expect(document.activeElement).toBe(pokeBtn)
    await act(async () => {
      fireEvent.click(pokeBtn)
    })

    expect(pokeCalls).toHaveLength(1)
    expect(pokeCalls[0]?.installation_id).toBe('webhook')
    expect(pokeCalls[0]?.binding_id).toBe('gh-pr')
    expect((pokeCalls[0]?.payload as Record<string, unknown>)?.source).toBe('patchbay_canvas')
  })

  it('sends no test signal on a double click or after focus leaves the armed button', async () => {
    const pokeCalls: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        pokeCalls.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        return jsonResponse({ event_id: 'evt-canvas-2', state: 'retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)
    const pokeBtn = view.getByTestId('pb-canvas-poke-webhook-gh-pr')

    // A double click is one press: its second click neither arms nor sends.
    await act(async () => { fireEvent.click(pokeBtn, { detail: 1 }) })
    await act(async () => { fireEvent.click(pokeBtn, { detail: 2 }) })
    expect(pokeCalls).toHaveLength(0)

    // Focus leaving the armed button disarms it, so the next press arms again.
    await act(async () => { fireEvent.blur(pokeBtn) })
    await act(async () => { fireEvent.click(pokeBtn, { detail: 1 }) })
    expect(pokeCalls).toHaveLength(0)

    await act(async () => { fireEvent.click(pokeBtn, { detail: 1 }) })
    expect(pokeCalls).toHaveLength(1)

    // A held Enter repeats its keydown; a repeat does not press the button again.
    const heldEnter = createEvent.keyDown(pokeBtn, { key: 'Enter', repeat: true })
    fireEvent(pokeBtn, heldEnter)
    expect(heldEnter.defaultPrevented).toBe(true)

    // Safari clears focus on mousedown, which would disarm the button between
    // its two presses. The press leaves focus where it is.
    const press = createEvent.mouseDown(pokeBtn)
    fireEvent(pokeBtn, press)
    expect(press.defaultPrevented).toBe(true)
  })

  it('blocks webhook drawer, manage buttons, and 1-click Poke for shared_read_only Admin (isAdmin=true, canWrite=false) across shelf and stage views, and forces drawer closed when canWrite flips false', async () => {
    const fetchSpy = vi.fn(async () => jsonResponse({}, 404))
    globalThis.fetch = fetchSpy as typeof fetch

    const snapshotWithStageLayout: PatchbaySnapshot = {
      ...snapshotWithWebhook,
      patches: [{
        ...snapshotWithWebhook.patches[0]!,
        layout: {
          bays: [{
            index: 0,
            bayId: 'bay-0',
            title: '1단',
            pinned: false,
            modules: [{ address: 'addon:ops/webhook', kind: 'ADDON', slotIndex: 0 }],
          }],
          cables: [],
        },
      }],
    }

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${false}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithStageLayout}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)

    // Shelf view hides all webhook mutation and 1-click poke controls for shared_read_only admin.
    expect(view.queryByTestId('pb-webhooks-btn')).toBeNull()
    expect(view.queryByTestId('pb-webhook-manage-webhook')).toBeNull()
    expect(view.queryByTestId('pb-canvas-poke-webhook-gh-pr')).toBeNull()
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()

    // Stage view also hides stage webhook manage and 1-click poke buttons.
    const stageBtn = Array.from(view.container.querySelectorAll('button')).find(
      (btn) => btn.textContent?.trim() === '신호 단',
    )
    expect(stageBtn).toBeDefined()
    await act(async () => {
      fireEvent.click(stageBtn!)
    })
    expect(view.queryByTestId('pb-stage-webhook-manage-webhook')).toBeNull()
    expect(view.queryByTestId('pb-stage-poke-webhook-gh-pr')).toBeNull()
    expect(view.queryByTestId('pb-stage-trigger-wizard')).toBeNull()

    // Now render writable admin, open the drawer, then flip canWrite -> false and confirm forced close.
    view.rerender(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithStageLayout}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-webhooks-btn'))
    })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).not.toBeNull()

    view.rerender(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${false}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithStageLayout}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()
    expect(view.queryByTestId('pb-webhooks-btn')).toBeNull()
    expect(view.queryByTestId('pb-stage-webhook-manage-webhook')).toBeNull()
    expect(view.queryByTestId('pb-stage-poke-webhook-gh-pr')).toBeNull()
    expect(view.queryByTestId('pb-stage-trigger-wizard')).toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('closes webhook drawer and hides webhook mutations & 1-click Poke during Preset Preview and Walkthrough sandboxes', async () => {
    const fetchSpy = vi.fn(async () => jsonResponse({}, 404))
    globalThis.fetch = fetchSpy as typeof fetch

    const snapshotWithPresets: PatchbaySnapshot = {
      ...snapshotWithWebhook,
      templates: shippedPresetTemplates,
    }

    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithPresets}
        initialWebhookDeclarations=${[multiPortWebhookDecl]}
      />
    `)

    // Writable live rack shows webhook controls and opens drawer.
    expect(view.queryByTestId('pb-webhooks-btn')).not.toBeNull()
    expect(view.queryByTestId('pb-webhook-manage-webhook')).not.toBeNull()
    expect(view.queryByTestId('pb-canvas-poke-webhook-gh-pr')).not.toBeNull()
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-webhooks-btn'))
    })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).not.toBeNull()

    // Entering Preset Preview immediately closes the drawer and hides all webhook mutation/poke controls.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-preset-menu-btn'))
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-preset-preset-it-studio'))
    })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()
    expect(view.queryByTestId('pb-webhooks-btn')).toBeNull()
    expect(view.queryByTestId('pb-webhook-manage-webhook')).toBeNull()
    expect(view.queryByTestId('pb-canvas-poke-webhook-gh-pr')).toBeNull()

    // Exiting Preset Preview restores toolbar button without auto-reopening the closed drawer.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-preset-exit'))
    })
    expect(view.queryByTestId('pb-webhooks-btn')).not.toBeNull()
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()

    // Open drawer again, then enter Walkthrough sandbox: drawer closes and mutation/poke controls hide.
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-webhooks-btn'))
    })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).not.toBeNull()
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-walkthrough-menu-btn'))
    })
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-walkthrough-track-basic-handoff'))
    })
    expect(view.queryByTestId('patchbay-webhooks-drawer')).toBeNull()
    expect(view.queryByTestId('pb-webhooks-btn')).toBeNull()
    expect(view.queryByTestId('pb-webhook-manage-webhook')).toBeNull()
    expect(view.queryByTestId('pb-canvas-poke-webhook-gh-pr')).toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('sends the declared signal type when a canvas binding uses a custom port', async () => {
    const pokeCalls: { payload: { trigger_kind: string } }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        pokeCalls.push(JSON.parse(String(init.body)))
        return jsonResponse({ event_id: 'evt-custom', state: 'already_retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch
    const decl: WebhookDeclarationInventory = {
      ...multiPortWebhookDecl, packageId: 'signal-triggers',
      bindings: [{
        ...multiPortWebhookDecl.bindings[0]!, id: 'git-watch', port: 'studio_updates',
        patchbayJack: 'addon:ops/webhook.out.studio_updates',
      }],
    }
    const view = render(html`
      <${PatchbayRack}
        isAdmin=${true}
        canWrite=${true}
        transport=${makeStubTransport()}
        initialSnapshot=${snapshotWithWebhook}
        initialWebhookDeclarations=${[decl]}
      />
    `)
    await act(async () => { fireEvent.click(view.getByTestId('pb-canvas-poke-webhook-git-watch')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-canvas-poke-webhook-git-watch')) })
    expect(pokeCalls.map((request) => request.payload.trigger_kind)).toEqual(['git_watch'])
    expect(view.container.querySelector('.pb-pulse-packet')).toBeNull()
  })

  it('separates a Stage Poke receipt from successive server dispatches and opens the wizard', async () => {
    let passageRead = true
    let lastFiredAt: number | null = 1_760_000_100
    const makeLiveSnapshot = (): PatchbaySnapshot => ({
      ...snapshotWithWebhook,
      passageReadError: passageRead ? null : 'passages: not a directory',
      patches: [{
        ...snapshotWithWebhook.patches[0]!,
        cables: [{
          id: 'c-wh-1',
          fromJack: 'addon:ops/webhook.out.github_event',
          toJack: 'keeper:maker.in.inbox',
          wake: 'NOW',
          whenFilter: '',
          excludeActor: false,
          gate: null,
          lastFiredAt,
          undelivered: passageRead ? [] : null,
          waiting: null,
        }],
        layout: {
          bays: [
            {
              index: 0,
              bayId: 'bay-0',
              title: '1단',
              pinned: false,
              modules: [{ address: 'addon:ops/webhook', kind: 'ADDON', slotIndex: 0 }],
            },
            {
              index: 1,
              bayId: 'bay-1',
              title: '2단',
              pinned: false,
              modules: [{ address: 'keeper:maker', kind: 'KEEPER', slotIndex: 0 }],
            },
          ],
          cables: [{ cableId: 'c-wh-1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
        },
      }],
    })

    const transport: PatchbayTransport = {
      ...makeStubTransport(),
      loadSnapshot: vi.fn(async () => ok(makeLiveSnapshot())),
    }

    let stagePokes = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/webhook-poke' && init?.method === 'POST') {
        stagePokes += 1
        return jsonResponse({ event_id: 'evt-stage-poke', state: 'retained', offered: true }, 202)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const rectSpy = vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      const jack = this.dataset.pbStageJack ?? this.dataset.pbJack
      if (jack === 'addon:ops/webhook.out.github_event') return new DOMRect(120, 80, 10, 10)
      if (jack === 'keeper:maker.in.inbox') return new DOMRect(360, 80, 10, 10)
      if (this.dataset.pbStageCard === 'addon:ops/webhook') return new DOMRect(20, 40, 110, 80)
      if (this.dataset.pbStageCard === 'keeper:maker') return new DOMRect(350, 40, 110, 80)
      return new DOMRect(0, 0, 800, 400)
    })

    try {
      const view = render(html`
        <${PatchbayRack}
          isAdmin=${true}
          canWrite=${true}
          transport=${transport}
          initialSnapshot=${makeLiveSnapshot()}
          initialWebhookDeclarations=${[multiPortWebhookDecl]}
          refreshToken=${1}
        />
      `)

      // Removing the shelf need not dispatch blur. Its first press cannot
      // confirm a new button for the same binding in the stage view.
      await act(async () => { fireEvent.click(view.getByTestId('pb-canvas-poke-webhook-gh-pr')) })
      // Switch to Stage view (`신호 단`). Initial load must NOT invent a false pulse.
      const stageBtn = Array.from(view.container.querySelectorAll('button')).find(
        (btn) => btn.textContent?.trim() === '신호 단',
      )
      expect(stageBtn).toBeDefined()
      await act(async () => {
        fireEvent.click(stageBtn!)
      })
      await vi.waitFor(() => expect(view.getByTestId('pb-stage-wire-c-wh-1')).not.toBeNull())
      expect(view.getByTestId('pb-stage-wire-c-wh-1').getAttribute('data-pulsing')).toBe('false')
      expect(view.getByTestId('pb-stage-trigger-wizard')).not.toBeNull()

      const wire = () => view.getByTestId('pb-stage-wire-c-wh-1')
      const card = () => view.getByTestId('pb-stage-card-keeper:maker')
      const refresh = async (token: number) => {
        await act(async () => {
          view.rerender(html`
            <${PatchbayRack}
              isAdmin=${true}
              canWrite=${true}
              transport=${transport}
              initialSnapshot=${makeLiveSnapshot()}
              initialWebhookDeclarations=${[multiPortWebhookDecl]}
              refreshToken=${token}
            />
          `)
        })
      }
      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      try {
        const stagePoke = () => view.getByTestId('pb-stage-poke-webhook-gh-pr')
        await act(async () => { fireEvent.click(stagePoke()) })
        expect(stagePokes).toBe(0)
        await act(async () => { fireEvent.blur(stagePoke()) })
        await act(async () => { fireEvent.click(stagePoke()) })
        expect(stagePokes).toBe(0)
        expect(document.activeElement).toBe(stagePoke())
        const heldEnter = createEvent.keyDown(stagePoke(), { key: 'Enter', repeat: true })
        fireEvent(stagePoke(), heldEnter)
        expect(heldEnter.defaultPrevented).toBe(true)
        const press = createEvent.mouseDown(stagePoke())
        fireEvent(stagePoke(), press)
        expect(press.defaultPrevented).toBe(true)
        await act(async () => { fireEvent.click(stagePoke()) })
        expect(stagePokes).toBe(1)
        expect(transport.loadSnapshot).toHaveBeenCalled()
        expect(wire().dataset.pulsing).toBe('false')
        expect(card().dataset.pulsed).toBe('false')

        lastFiredAt = 1_760_000_250
        await refresh(2)
        const first = view.getByTestId('pb-stage-observed-c-wh-1')
        expect(wire().dataset.activity).toBe('observed')
        expect(card().dataset.pulsed).toBe('true')
        await refresh(3)
        expect(view.getByTestId('pb-stage-observed-c-wh-1')).toBe(first)
        lastFiredAt = 1_760_000_251
        await refresh(4)
        expect(view.getByTestId('pb-stage-observed-c-wh-1')).not.toBe(first)
        await act(async () => { vi.advanceTimersByTime(PULSE_HOP_DURATION_MS) })
        expect(wire().dataset.pulsing).toBe('false')
        expect(card().dataset.pulsed).toBe('false')

        passageRead = false
        lastFiredAt = null
        await refresh(5)
        passageRead = true
        lastFiredAt = 1_760_000_251
        await refresh(6)
        expect(wire().dataset.pulsing).toBe('false')
        lastFiredAt = 1_760_000_252
        await refresh(7)
        expect(wire().dataset.pulsing).toBe('true')
        await act(async () => { bumpSessionEpoch() })
        expect(wire().dataset.pulsing).toBe('false')
        lastFiredAt = 1_760_000_300
        await refresh(8)
        expect(wire().dataset.pulsing).toBe('false')
      } finally {
        vi.useRealTimers()
      }

      // Clicking Stage toolbar "+ 트리거 마법사" opens the Wizard drawer directly.
      await act(async () => {
        fireEvent.click(view.getByTestId('pb-stage-trigger-wizard'))
      })
      expect(view.getByTestId('patchbay-webhooks-drawer')).not.toBeNull()
    } finally {
      rectSpy.mockRestore()
    }
  })
})
