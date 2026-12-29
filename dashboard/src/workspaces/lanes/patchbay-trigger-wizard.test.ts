// @vitest-environment jsdom
import { act, createEvent, fireEvent, render } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import type { WebhookDeclarationInventory } from '../runtime/addon-webhooks'
import { PatchbayTriggerWizard } from './patchbay-trigger-wizard'
import { jsonResponse, multiPortWebhookDecl, setUpWebhooks } from './patchbay-webhooks.test-fixture'

describe('the trigger wizard', () => {
  setUpWebhooks()

  it('does not auto-hijack a private keeper-owned declaration when selecting a trigger in the wizard', async () => {
    const privateKeeperDecl: WebhookDeclarationInventory = {
      ...multiPortWebhookDecl,
      installationId: 'alice-private',
      bindings: [{
        ...multiPortWebhookDecl.bindings[0]!,
        id: 'alice-gh',
        identity: { kind: 'keeper', keeper: 'alice' },
        canProvision: false,
      }],
    }
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[privateKeeperDecl]}
        keepers=${['maker']}
        groups=${[]}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github'))
    })
    // Planned route should use a fresh webhook-hub installation rather than alice-private.
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('addon:default/webhook-hub.out.github_event')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).not.toContain('alice-private')
  })

  it('prevents Enter in pb-wiz-target-search from submitting the wizard form', async () => {
    const fetchSpy = vi.fn(async () => jsonResponse({}, 404))
    globalThis.fetch = fetchSpy as typeof fetch

    const nineKeepers = ['k1', 'k2', 'k3', 'k4', 'k5', 'k6', 'k7', 'k8', 'k9']
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${nineKeepers}
        groups=${[]}
        wirePatch=${{ kind: 'saved', id: 'wh-flow', name: 'Webhook Flow', enabled: true }}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github'))
    })
    const targetSearch = view.getByTestId('pb-wiz-target-search') as HTMLInputElement
    await act(async () => {
      fireEvent.input(targetSearch, { target: { value: 'k7' } })
    })

    const enterEvent = createEvent.keyDown(targetSearch, { key: 'Enter' })
    await act(async () => {
      fireEvent(targetSearch, enterEvent)
    })

    expect(enterEvent.defaultPrevented).toBe(true)
    expect(fetchSpy).not.toHaveBeenCalled()
    expect(view.queryByTestId('pb-trigger-wizard-step2')).not.toBeNull()
    expect(view.queryByTestId('pb-trigger-wizard-done')).toBeNull()
  })

  it('ignores Escape during IME composition (nativeEvent.isComposing or keyCode 229) in both pb-wiz-search and pb-wiz-target-search', async () => {
    const nineKeepers = ['k1', 'k2', 'k3', 'k4', 'k5', 'k6', 'k7', 'k8', 'k9']
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${nineKeepers}
        groups=${[]}
        wirePatch=${{ kind: 'saved', id: 'wh-flow', name: 'Webhook Flow', enabled: true }}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    // Step 1: pb-wiz-search
    const searchInput = view.getByTestId('pb-wiz-search') as HTMLInputElement
    await act(async () => {
      fireEvent.input(searchInput, { target: { value: '깃헙' } })
    })
    await act(async () => {
      fireEvent.keyDown(searchInput, { key: 'Escape', isComposing: true })
    })
    expect(searchInput.value).toBe('깃헙')

    await act(async () => {
      fireEvent.keyDown(searchInput, { key: 'Escape', keyCode: 229 })
    })
    expect(searchInput.value).toBe('깃헙')

    // Non-composing Escape still clears the search query.
    await act(async () => {
      fireEvent.keyDown(searchInput, { key: 'Escape', isComposing: false })
    })
    expect(searchInput.value).toBe('')

    // Step 2: pb-wiz-target-search
    await act(async () => {
      fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github'))
    })
    const targetSearch = view.getByTestId('pb-wiz-target-search') as HTMLInputElement
    await act(async () => {
      fireEvent.input(targetSearch, { target: { value: 'k7' } })
    })
    await act(async () => {
      fireEvent.keyDown(targetSearch, { key: 'Escape', isComposing: true })
    })
    expect(targetSearch.value).toBe('k7')

    await act(async () => {
      fireEvent.keyDown(targetSearch, { key: 'Escape', keyCode: 229 })
    })
    expect(targetSearch.value).toBe('k7')

    await act(async () => {
      fireEvent.keyDown(targetSearch, { key: 'Escape', isComposing: false })
    })
    expect(targetSearch.value).toBe('')
  })

  it('keeps group identity across duplicate names, renames and removal before submission', () => {
    const wizard = (name: string | null) => html`
      <${PatchbayTriggerWizard} declarations=${[]} initialChoiceId="wh-github" keepers=${[]}
        groups=${[{ id: 'south', name: '운영' }, ...(name ? [{ id: 'north', name }] : [])]}
        wirePatch=${{ kind: 'saved', id: 'news', name: '새 소식', enabled: true }} onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(wizard('운영'))
    fireEvent.click(view.getByRole('radio', { name: '그룹 · 운영 (north)' }))
    view.rerender(wizard('긴급 운영'))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('긴급 운영 (north)')
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('group:north.in.')
    view.rerender(wizard(null))
    expect(view.queryByTestId('pb-wiz-route-preview')).toBeNull()
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
  })

  it('does not carry the delivery of one trigger over to the next', () => {
    const view = render(html`
      <${PatchbayTriggerWizard} declarations=${[multiPortWebhookDecl]} keepers=${[]} groups=${[{ id: 'ops', name: 'ops' }]}
        initialChoiceId="wh-github" onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `)
    fireEvent.click(view.getByRole('button', { name: /broadcast/ }))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('group:ops.in.broadcast')
    fireEvent.click(view.getByRole('button', { name: /다른 트리거 고르기/ }))
    fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github'))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('group:ops.in.dispatch_one')
  })

  it('distinguishes an unresolved patch from a proposed new enabled patch before saving', () => {
    const wizard = (kind: 'loading' | 'create') => html`
      <${PatchbayTriggerWizard} declarations=${[]} initialChoiceId="wh-github" keepers=${['maker']} groups=${[]}
        wirePatch=${kind === 'create' ? { kind, id: 'trigger-flow-2' } : { kind }}
        onSelectInstallation=${vi.fn()} onRefreshAll=${vi.fn()} />
    `
    const view = render(wizard('loading'))
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
    view.rerender(wizard('create'))
    expect(view.getByTestId('pb-wiz-route-preview').textContent).toContain('trigger-flow-2 생성 및 활성화')
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(false)
  })

  function targetWizard(keepers: readonly string[], preferredKeeper?: string) {
    return html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        loading=${false}
        preferredKeeper=${preferredKeeper}
        keepers=${keepers}
        groups=${[]}
        activePatchName=${null}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `
  }

  it('preserves the explicit later choice when opening the configuration step', async () => {
    const view = render(targetWizard(['alice', 'bob'], 'bob'))
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-target-none')) })
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github')) })
    expect(view.getByTestId('pb-wiz-target-none').getAttribute('aria-checked')).toBe('true')
    expect(view.getByTestId('pb-wiz-target-keeper-bob').getAttribute('aria-checked')).toBe('false')
  })

  it('does not reroute an unavailable selection to the first remaining Keeper', async () => {
    const fetchSpy = vi.fn(async () => jsonResponse({}, 404))
    globalThis.fetch = fetchSpy as typeof fetch
    const view = render(targetWizard(['alice', 'bob']))
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-target-keeper-bob')) })
    view.rerender(targetWizard(['alice']))
    const quick = view.getByTestId('pb-wiz-quick-wh-github') as HTMLButtonElement
    await act(async () => { fireEvent.click(quick) })
    expect(fetchSpy).not.toHaveBeenCalled()
    expect(quick.disabled).toBe(true)
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github')) })
    await act(async () => { fireEvent.submit(view.getByTestId('pb-trigger-wizard-step2')) })
    expect(fetchSpy).not.toHaveBeenCalled()
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(true)
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-target-keeper-alice')) })
    expect((view.getByTestId('pb-wiz-submit') as HTMLButtonElement).disabled).toBe(false)
  })

  it('keeps a manual override when the deep-linked Keeper arrives late', async () => {
    const view = render(targetWizard(['alice', 'eve'], 'bob'))
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-target-keeper-eve')) })
    view.rerender(targetWizard(['alice', 'eve', 'bob'], 'bob'))
    expect(view.getByTestId('pb-wiz-quick-target-keeper-eve').getAttribute('aria-checked')).toBe('true')
    expect(view.getByTestId('pb-wiz-quick-wh-github').textContent).toContain('@eve')
  })

  it('waits for a deep-linked target before offering quick connect', async () => {
    const view = render(targetWizard(['alice'], 'bob'))
    expect((view.getByTestId('pb-wiz-quick-wh-github') as HTMLButtonElement).disabled).toBe(true)
    view.rerender(targetWizard(['alice', 'bob'], 'bob'))
    expect((view.getByTestId('pb-wiz-quick-wh-github') as HTMLButtonElement).disabled).toBe(false)
    expect(view.getByTestId('pb-wiz-quick-wh-github').textContent).toContain('@bob')
  })

  it('routes 1-click quick connect to Step 2 instead of silently escalating a disabled declaration', async () => {
    const mutated: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if ((init?.method ?? 'GET').toUpperCase() === 'POST') mutated.push(String(input))
      return jsonResponse({}, 404)
    }) as typeof fetch

    const disabledDecl = { ...multiPortWebhookDecl, enabled: false, operatorAuthority: false }
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[disabledDecl]}
        loading=${false}
        preferredInstallationId="webhook"
        keepers=${['alice']}
        groups=${[]}
        activePatchName="ops-flow"
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-quick-wh-github')) })
    expect(view.getByTestId('pb-trigger-wizard-step2')).not.toBeNull()
    expect(mutated).toEqual([])
  })

  it('supports roving tabIndex and keyboard navigation on category tabs and target radiogroups', async () => {
    const nineKeepers = ['k1', 'k2', 'k3', 'k4', 'k5', 'k6', 'k7', 'k8', 'k9']
    const view = render(html`
      <${PatchbayTriggerWizard}
        declarations=${[multiPortWebhookDecl]}
        keepers=${nineKeepers}
        groups=${[]}
        wirePatch=${{ kind: 'saved', id: 'wh-flow', name: 'Webhook Flow', enabled: true }}
        onSelectInstallation=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)

    // Step 1: pb-wiz-cats roving tabIndex + Arrow/Home/End wrap (ignoring modified/IME keys)
    const catTabs = Array.from(view.container.querySelectorAll<HTMLButtonElement>('.pb-wiz-cats [role="tab"]'))
    expect(catTabs.length).toBeGreaterThanOrEqual(3)
    const firstTab = catTabs[0]!
    const secondTab = catTabs[1]!
    const lastTab = catTabs[catTabs.length - 1]!
    expect(firstTab.tabIndex).toBe(0)
    expect(secondTab.tabIndex).toBe(-1)
    expect(lastTab.tabIndex).toBe(-1)

    firstTab.focus()
    fireEvent.keyDown(firstTab, { key: 'ArrowRight', ctrlKey: true })
    expect(document.activeElement).toBe(firstTab)
    fireEvent.keyDown(firstTab, { key: 'ArrowRight', isComposing: true })
    expect(document.activeElement).toBe(firstTab)

    fireEvent.keyDown(firstTab, { key: 'ArrowRight' })
    expect(document.activeElement).toBe(secondTab)
    fireEvent.keyDown(secondTab, { key: 'ArrowLeft' })
    expect(document.activeElement).toBe(firstTab)
    fireEvent.keyDown(firstTab, { key: 'ArrowLeft' })
    expect(document.activeElement).toBe(lastTab)
    fireEvent.keyDown(lastTab, { key: 'Home' })
    expect(document.activeElement).toBe(firstTab)
    fireEvent.keyDown(firstTab, { key: 'End' })
    expect(document.activeElement).toBe(lastTab)

    // Step 2: target radiogroup arrow-key selection + filtered fallback tabIndex on pb-wiz-target-none.
    // With 9 keepers and no preferredKeeper, defaultTarget starts on 'none'.
    await act(async () => { fireEvent.click(view.getByTestId('pb-wiz-choice-wh-github')) })
    const noneRadio = view.getByTestId('pb-wiz-target-none') as HTMLButtonElement
    const k1Radio = view.getByTestId('pb-wiz-target-keeper-k1') as HTMLButtonElement
    const k2Radio = view.getByTestId('pb-wiz-target-keeper-k2') as HTMLButtonElement
    const k9Radio = view.getByTestId('pb-wiz-target-keeper-k9') as HTMLButtonElement
    expect(noneRadio.getAttribute('aria-checked')).toBe('true')
    expect(noneRadio.tabIndex).toBe(0)
    expect(k1Radio.getAttribute('aria-checked')).toBe('false')
    expect(k1Radio.tabIndex).toBe(-1)

    noneRadio.focus()
    await act(async () => { fireEvent.keyDown(noneRadio, { key: 'ArrowRight', ctrlKey: true }) })
    expect(document.activeElement).toBe(noneRadio)
    expect(noneRadio.getAttribute('aria-checked')).toBe('true')
    await act(async () => { fireEvent.keyDown(noneRadio, { key: 'ArrowRight', isComposing: true }) })
    expect(document.activeElement).toBe(noneRadio)
    expect(noneRadio.getAttribute('aria-checked')).toBe('true')

    await act(async () => { fireEvent.keyDown(noneRadio, { key: 'ArrowRight' }) })
    expect(document.activeElement).toBe(k1Radio)
    expect(k1Radio.getAttribute('aria-checked')).toBe('true')
    expect(k1Radio.tabIndex).toBe(0)
    expect(noneRadio.tabIndex).toBe(-1)

    await act(async () => { fireEvent.keyDown(k1Radio, { key: 'ArrowDown' }) })
    expect(document.activeElement).toBe(k2Radio)
    expect(k2Radio.getAttribute('aria-checked')).toBe('true')
    expect(k2Radio.tabIndex).toBe(0)
    expect(k1Radio.tabIndex).toBe(-1)

    await act(async () => { fireEvent.keyDown(k2Radio, { key: 'End' }) })
    expect(document.activeElement).toBe(k9Radio)
    expect(k9Radio.getAttribute('aria-checked')).toBe('true')
    await act(async () => { fireEvent.keyDown(k9Radio, { key: 'ArrowRight' }) })
    expect(document.activeElement).toBe(noneRadio)
    expect(noneRadio.getAttribute('aria-checked')).toBe('true')
    await act(async () => { fireEvent.keyDown(noneRadio, { key: 'ArrowLeft' }) })
    expect(document.activeElement).toBe(k9Radio)
    expect(k9Radio.getAttribute('aria-checked')).toBe('true')

    // Filtering out the selected Keeper falls back tabIndex=0 onto pb-wiz-target-none so focus is never stranded.
    const targetSearch = view.getByTestId('pb-wiz-target-search') as HTMLInputElement
    await act(async () => { fireEvent.input(targetSearch, { target: { value: 'k7' } }) })
    expect(view.queryByTestId('pb-wiz-target-keeper-k9')).toBeNull()
    const filteredNone = view.getByTestId('pb-wiz-target-none') as HTMLButtonElement
    const k7Radio = view.getByTestId('pb-wiz-target-keeper-k7') as HTMLButtonElement
    expect(filteredNone.tabIndex).toBe(0)
    expect(k7Radio.tabIndex).toBe(-1)

    filteredNone.focus()
    await act(async () => { fireEvent.keyDown(filteredNone, { key: 'ArrowRight' }) })
    expect(document.activeElement).toBe(k7Radio)
    expect(k7Radio.getAttribute('aria-checked')).toBe('true')
    expect(k7Radio.tabIndex).toBe(0)
    expect(filteredNone.tabIndex).toBe(-1)
  })
})
