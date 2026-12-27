import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { shellToasts } from '../../shell/shell-state'
import { computePosterVariation } from './lane-generative-poster'
import {
  AI_COVER_EXHAUSTED_NOTE,
  AI_COVER_UNAVAILABLE_STATUS,
  BUILT_IN_LANE_COVERS,
  isAiCoverQuotaExhausted,
  LaneHeadTile,
  resetAiCoverSessionForTest,
  resolveLaneCoverSrc,
} from './lane-head-tile'
import {
  isPosterCoverSlug,
  isValidLaneCover,
  nextPosterCoverSlug,
  LANE_ARCHETYPE_META,
  LANE_ARCHETYPES,
  resolvePatchIdentity,
} from './lane-identity'
import {
  removeUtilityFromPatch,
  renderPatchToml,
  type PatchbayPatch,
  type PatchbaySnapshot,
} from '../../patchbay/patchbay-model'
import { forgetUnsavedPatch, keepUnsavedPatch } from '../../patchbay/patchbay-drafts'
import { PatchbayRack } from './patchbay-rack'
import { storageFailureMessage } from './patchbay-rack-helpers'
import { PATCHBAY_PRESET_CATEGORIES } from './patchbay-presets'
import { PATCHBAY_PRESETS, findPatchbayPreset } from './patchbay-server-presets.test-fixture'
import { defaultPatchbayTransport, type PatchbayTransport } from '../../patchbay/patchbay-relay'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { leavePage, toggleSeat } from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

// A patch left unsaved outlives the rack for the signed-in session. Each test starts a new one.
beforeEach(() => {
  bumpSessionEpoch()
})

describe('v6 lane identity, hybrid covers & TOML metadata', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAiCoverSessionForTest()
  })

  afterEach(() => {
    container.remove()
    resetAiCoverSessionForTest()
    vi.restoreAllMocks()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
    resourceCache.clearAll()
  })

  it('enforces strict CSP-safe cover slug and root-relative path validation', () => {
    for (const opt of BUILT_IN_LANE_COVERS) {
      expect(isValidLaneCover(opt.slug)).toBe(true)
      expect(resolveLaneCoverSrc(opt.slug)).toBeTruthy()
    }
    expect(isValidLaneCover('goal-q4-2026')).toBe(true)
    expect(isValidLaneCover('/dashboard/assets/lanes/custom_01.webp')).toBe(true)
    expect(resolveLaneCoverSrc('/dashboard/assets/custom.webp')).toBe('/dashboard/assets/custom.webp')

    const badCovers = [
      '',
      '   ',
      'Upper-Slug',
      '-leading-dash',
      'trailing-dash-',
      'double--dash',
      'a'.repeat(65),
      '/',
      `/${'a'.repeat(256)}`,
      '//evil.example/cover.png',
      '/assets/../secret.png',
      '../escape.png',
      'https://evil.example/cover.png',
      'http://evil.example/cover.png',
      'javascript:alert(1)',
      'data:image/svg+xml;base64,PHN2Zz4=',
      '/assets/with space.png',
      '/assets/ctrl\nchar.png',
    ]
    for (const bad of badCovers) {
      expect(isValidLaneCover(bad)).toBe(false)
      expect(resolveLaneCoverSrc(bad)).toBeNull()
    }
  })

  it('emits optional archetype and cover in renderPatchToml without requiring operator_authority', () => {
    const patch: PatchbayPatch = {
      id: 'meta-patch',
      name: '메타 패치',
      description: '',
      enabled: true,
      operatorAuthority: false,
      archetype: 'goal',
      cover: 'goal-campaign',
      toml: '',
      walks: [],
      utilities: [],
      cables: [],
    }
    const toml = renderPatchToml(patch)
    expect(toml).toContain('operator_authority = false')
    expect(toml).toContain('archetype = "goal"')
    expect(toml).toContain('cover = "goal-campaign"')

    const omitted = renderPatchToml({ ...patch, archetype: null, cover: null })
    expect(omitted).not.toContain('archetype =')
    expect(omitted).not.toContain('cover =')

    // Every shipped template names a kind and a cover the rack can draw; the values live in its TOML.
    expect(PATCHBAY_PRESETS.length).toBeGreaterThan(0)
    for (const preset of PATCHBAY_PRESETS) {
      expect(preset.patch.toml).toContain('operator_authority = false')
      expect(preset.patch.archetype).not.toBeNull()
      expect(isValidLaneCover(preset.patch.cover ?? '')).toBe(true)
    }
  })

  it('writes mounted modules and pinned bays back when a patch is saved', () => {
    const patch: PatchbayPatch = {
      id: 'staged',
      name: 'Staged',
      description: '',
      enabled: true,
      operatorAuthority: false,
      mounted: ['keeper:scout', 'utility:hold'],
      bays: [
        { bayId: 'intake', title: 'Intake "first"', modules: ['domain:tasks', 'keeper:scout'] },
        { bayId: 'review', title: 'Review', modules: ['utility:hold'] },
      ],
      toml: '',
      walks: [],
      utilities: [{ id: 'hold', kind: 'GATE', gate: 'true', branches: [] }],
      cables: [],
    }
    const toml = renderPatchToml(patch)
    // `mounted` is a key of [patch], so it sits before the first table header.
    const header = toml.split('[[')[0] ?? ''
    expect(header).toContain('mounted = ["keeper:scout", "utility:hold"]')
    expect(toml).toContain(
      ['[[bays]]', 'id = "intake"', 'title = "Intake \\"first\\""', 'modules = ["domain:tasks", "keeper:scout"]'].join('\n'),
    )
    expect(toml).toContain(['[[bays]]', 'id = "review"', 'title = "Review"', 'modules = ["utility:hold"]'].join('\n'))
    expect(toml.indexOf('id = "intake"')).toBeLessThan(toml.indexOf('id = "review"'))

    // A patch with neither writes neither key.
    const bare = renderPatchToml({ ...patch, mounted: [], bays: [] })
    expect(bare).not.toContain('mounted =')
    expect(bare).not.toContain('[[bays]]')
    const { mounted: _mounted, bays: _bays, ...withoutBoth } = patch
    expect(renderPatchToml(withoutBoth)).toBe(bare)
  })

  it('removes a utility with its cables, its mounted card and its place in pinned bays', () => {
    const patch: PatchbayPatch = {
      id: 'staged',
      name: 'Staged',
      description: '',
      enabled: true,
      operatorAuthority: false,
      mounted: ['keeper:scout', 'utility:hold', 'utility:holder'],
      bays: [
        { bayId: 'intake', title: 'Intake', modules: ['keeper:scout', 'utility:hold'] },
        { bayId: 'review', title: 'Review', modules: ['utility:hold'] },
      ],
      toml: '',
      walks: [],
      utilities: [
        { id: 'hold', kind: 'GATE', gate: 'true', branches: [] },
        { id: 'holder', kind: 'GATE', gate: 'true', branches: [] },
      ],
      cables: [
        {
          id: 'into-hold',
          fromJack: 'keeper:scout.out.turn_closed',
          toJack: 'utility:hold.in.signal',
          wake: 'CARRY',
          whenFilter: 'any',
          excludeActor: false,
          gate: null,
        },
        {
          id: 'into-holder',
          fromJack: 'keeper:scout.out.turn_closed',
          toJack: 'utility:holder.in.signal',
          wake: 'CARRY',
          whenFilter: 'any',
          excludeActor: false,
          gate: null,
        },
      ],
    }
    const next = removeUtilityFromPatch(patch, 'hold')
    expect(next.utilities.map((u) => u.id)).toEqual(['holder'])
    expect(next.cables.map((c) => c.id)).toEqual(['into-holder'])
    // `utility:holder` only shares a prefix with the removed address and stays.
    expect(next.mounted).toEqual(['keeper:scout', 'utility:holder'])
    // The server refuses a pinned bay with no module, so `review` goes with its last card.
    expect(next.bays).toEqual([{ bayId: 'intake', title: 'Intake', modules: ['keeper:scout'] }])
    expect(renderPatchToml(next)).not.toContain('utility:hold"')
  })

  it('leaves the kind empty until a person picks it: no patch gets one from its contents', () => {
    const cabled: PatchbayPatch = {
      id: 'signals',
      name: 'Signals',
      description: '',
      enabled: true,
      operatorAuthority: false,
      toml: '',
      walks: [],
      utilities: [{ id: 'hold', kind: 'GATE', gate: 'goal_phase:g-9=executing', branches: [] }],
      cables: [
        { id: 'a', fromJack: 'addon:run1/wkbl.out.summary', toJack: 'group:builders.in.dispatch_one', wake: 'NOW', whenFilter: 'goal:g-9', excludeActor: false, gate: null },
        { id: 'b', fromJack: 'tool:masc_transition.out.failed', toJack: 'group:reviewers.in.dispatch_one', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null },
      ],
    }
    expect(resolvePatchIdentity(cabled).archetype).toBeNull()
    expect(resolvePatchIdentity({ ...cabled, archetype: 'watch' }).archetype).toBe('watch')

    // Four kinds, four names, no cover shares one, and a preset category named after a kind uses that kind's name.
    const names = LANE_ARCHETYPES.map((meta) => meta.label)
    expect(new Set(names).size).toBe(names.length)
    expect(BUILT_IN_LANE_COVERS.filter((cover) => names.includes(cover.label))).toEqual([])
    expect(PATCHBAY_PRESET_CATEGORIES.find((cat) => cat.id === 'pipeline')?.label.startsWith(LANE_ARCHETYPE_META.pipeline.label)).toBe(true)
  })

  it('opens the patch the address names when it mounts, keeps a restored draft, and says when the patch is missing', async () => {
    const base = makeFixtureSnapshot()
    const snap: PatchbaySnapshot = {
      ...base,
      patches: [base.patches[0]!, { ...base.patches[0]!, id: 'second', name: 'Second' }],
    }
    const transport: PatchbayTransport = {
      loadSnapshot: async () => ok(snap),
      savePatch: async (id, toml) => ok({ kind: 'saved', patch: { ...snap.patches[0]!, id, toml } }),
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      saveGroup: async (input) => ok({ kind: 'saved', group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null } }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
    }
    const lastToastId = () => Math.max(0, ...shellToasts.peek().map((t) => t.id))
    const tonesAfter = (mark: number) => shellToasts.peek().filter((t) => t.id > mark).map((t) => t.tone)
    const messagesAfter = (mark: number) => shellToasts.peek().filter((t) => t.id > mark).map((t) => t.message)
    // Each view switch mounts a new rack, so each case renders into a new host.
    const mount = (requestedPatchId: string, using: PatchbayTransport = transport, initialSnapshot?: PatchbaySnapshot) => {
      const host = document.createElement('div')
      document.body.appendChild(host)
      const shown: Array<string | null> = []
      const rendered = render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          transport: using,
          initialSnapshot,
          requestedPatchId,
          onShownPatchChange: (patchId: string | null) => shown.push(patchId),
        }),
        { container: host },
      )
      return {
        // The saved patch the rack reported showing, which the address follows.
        shown: () => shown.at(-1),
        select: () => (host.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement | null)?.value,
        loaded: () => host.querySelectorAll('[data-testid="patchbay-patch-select"] option').length === 2,
        enabled: () => host.querySelector('[data-testid="patchbay-toggle-enabled"]')?.getAttribute('data-active'),
        unmount: () => {
          rendered.unmount()
          host.remove()
        },
      }
    }

    // The address names the second patch: the rack opens it.
    forgetUnsavedPatch()
    let mark = lastToastId()
    const opened = mount('second')
    await waitFor(() => expect(opened.loaded()).toBe(true))
    expect(opened.select()).toBe('second')
    expect(opened.shown()).toBe('second')
    expect(tonesAfter(mark)).toEqual([])
    opened.unmount()

    // A draft not saved yet holds the rack: it stays, and the notice says the named patch did not open.
    keepUnsavedPatch({ ...snap.patches[0]!, enabled: false }, false)
    mark = lastToastId()
    const held = mount('second')
    await waitFor(() => expect(held.loaded()).toBe(true))
    expect(held.select()).toBe(base.patches[0]!.id)
    expect(held.enabled()).toBe('false')
    expect(held.shown()).toBe(base.patches[0]!.id)
    expect(tonesAfter(mark)).toEqual(['info'])
    expect(messagesAfter(mark)[0]).toContain(snap.patches[0]!.name)
    held.unmount()
    forgetUnsavedPatch()

    // The rule's patch disappeared. The link still names a saved patch and the rule must not follow it.
    for (const initial of [undefined, snap]) {
      const gone = { ...snap.patches[0]!, id: 'removed', name: 'previous' }
      keepUnsavedPatch(gone, false, {
        rule: { initialKeeper: 'desk', rule: { keeper: 'desk', writers: ['guest'], ask: [] } },
        patchEdited: false,
      })
      mark = lastToastId()
      const removed = mount('second', transport, initial)
      await waitFor(() => expect(removed.shown()).toBe('second'))
      expect(removed.select()).toBe('second')
      expect(tonesAfter(mark)).toEqual(['info'])
      expect(messagesAfter(mark)[0]).toContain(gone.name)
      removed.unmount()
      expect(leavePage()).toBe(false)
    }

    // A patch the list does not hold: the first patch opens, and an error says why.
    mark = lastToastId()
    const missing = mount('missing')
    await waitFor(() => expect(missing.loaded()).toBe(true))
    expect(missing.select()).toBe(base.patches[0]!.id)
    expect(missing.shown()).toBe(base.patches[0]!.id)
    expect(tonesAfter(mark)).toEqual(['error'])
    expect(messagesAfter(mark)[0]).toContain('missing')
    expect(messagesAfter(mark)[0]).toContain(base.patches[0]!.id)
    missing.unmount()

    // With no patch at all nothing opens, and the notice does not claim one did.
    mark = lastToastId()
    const empty = mount('missing', { ...transport, loadSnapshot: async () => ok({ ...snap, patches: [] }) })
    await waitFor(() => expect(tonesAfter(mark)).toEqual(['error']))
    expect(messagesAfter(mark)[0]).toContain('missing')
    expect(messagesAfter(mark)[0]).not.toContain(base.patches[0]!.id)
    expect(empty.shown()).toBeNull()
    empty.unmount()
  })

  it('shows a patch kind only when its TOML holds one, under the name the list uses', async () => {
    const snap = makeFixtureSnapshot()
    expect(snap.patches[0]!.archetype ?? null).toBeNull()
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: snap }), { container })
    })
    const headBtn = container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement
    expect(headBtn.hasAttribute('data-archetype')).toBe(false)
    expect(headBtn.querySelector('.pb-lane-head-arch')).toBeNull()

    await act(async () => {
      fireEvent.click(headBtn)
    })
    const popover = container.querySelector('[data-testid="pb-lane-head-popover"]') as HTMLElement
    expect(popover.querySelector('[data-testid="pb-lane-head-popover-arch-none"]')?.getAttribute('aria-pressed')).toBe('true')
    expect(popover.querySelector('[data-testid="pb-lane-head-popover-arch-note"]')).not.toBeNull()
    // A patch keeps the kind in its TOML, not on this device.

    await act(async () => {
      fireEvent.click(popover.querySelector('[data-testid="pb-lane-head-popover-arch-watch"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-lane-head-btn"] .pb-lane-head-arch')?.textContent?.trim())
      .toBe(LANE_ARCHETYPE_META.watch.label)
    expect(container.querySelector('[data-testid="pb-lane-head-popover-arch-watch"]')?.textContent?.trim())
      .toBe(LANE_ARCHETYPE_META.watch.label)
  })

  it('falls back to geometric SVG signature tile when a root-relative cover image fails to load', async () => {
    await act(async () => {
      render(
        h(LaneHeadTile, {
          archetype: 'watch',
          seed: 'fallback-seed',
          cover: '/dashboard/assets/missing.webp',
          size: 'flagship',
        }),
        { container },
      )
    })
    const img = container.querySelector('img.lh-cover-img')
    expect(img).not.toBeNull()
    expect(container.querySelector('.lh-tile')?.getAttribute('data-has-cover')).toBe('true')

    await act(async () => {
      fireEvent.error(img!)
    })
    expect(container.querySelector('img.lh-cover-img')).toBeNull()
    expect(container.querySelector('svg.lh-crest-svg')).not.toBeNull()
    expect(container.querySelector('.lh-tile')?.getAttribute('data-has-cover')).toBe('false')
  })

  it('renders Bar 1 Representative Head, bounded zones, preset covers, and persists archetype/cover via savePatch', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const snap = makeFixtureSnapshot()
    const transport: PatchbayTransport = {
      loadSnapshot: async () => ok(snap),
      savePatch: async (id, toml) => {
        savedCalls.push({ id, toml })
        return ok({
          kind: 'saved',
          patch: { ...snap.patches[0]!, id, toml, archetype: 'goal', cover: 'goal-campaign' },
        })
      },
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      saveGroup: async (input) => ok({
        kind: 'saved',
        group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
      }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snap,
          transport,
        }),
        { container },
      )
    })

    // Strictly 2 header bars + the 상태 sentence + bounded functional zones
    expect(container.querySelectorAll('.pb-header, .pb-bar2')).toHaveLength(2)
    expect(container.querySelector('[data-testid="pb-status-line"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-zone-sources"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-zone-logic"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-zone-voices"]')).not.toBeNull()
    // Zero nested buttons
    expect(container.querySelectorAll('button button')).toHaveLength(0)

    // Open head config popover & override archetype + cover
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-lane-head-popover"]')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-popover-arch-goal"]') as HTMLButtonElement)
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-popover-cover-goal-campaign"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-lane-head-btn"] img.lh-cover-img')).not.toBeNull()

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.toml).toContain('archetype = "goal"')
    expect(savedCalls[0]!.toml).toContain('cover = "goal-campaign"')
    expect(savedCalls[0]!.toml).toContain('operator_authority = false')

    // Reset to the defaults: no kind and no cover, so the head draws the patch's own poster
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-popover-reset"]') as HTMLButtonElement)
    })
    const headPoster = () => container.querySelector('[data-testid="pb-lane-head-btn"] svg.lh-poster-svg')
    expect(container.querySelector('[data-testid="pb-lane-head-btn"] img.lh-cover-img')).toBeNull()
    const own = headPoster()?.outerHTML
    expect(own).toBeTruthy()

    // Click `새 포스터 구도` reroll button -> draws another poster and keeps its slug
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lane-head-reroll"]') as HTMLButtonElement)
    })
    expect(headPoster()).not.toBeNull()
    expect(headPoster()?.outerHTML).not.toBe(own)
    expect(container.querySelector('[data-testid="lane-head-reroll"]')?.getAttribute('aria-pressed')).toBe('true')

    // Preset menu shows `.webp` cover thumbnails grouped into 4 categories
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    expect(container.querySelectorAll('[data-testid="pb-preset-deck"] img.lh-cover-img')).toHaveLength(PATCHBAY_PRESETS.length)
    expect(container.querySelector('[data-testid="pb-preset-cat-starter"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-preset-cat-tools_addons"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-preset-cat-operations"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-preset-cat-pipeline"]')).not.toBeNull()
  })

  it('exits an edited preset preview cleanly on snapshot refresh without binding another patch to preset id (P2-1)', async () => {
    const base = makeFixtureSnapshot()
    const refreshedSnap: PatchbaySnapshot = {
      ...base,
      patches: [
        {
          ...base.patches[0]!,
          name: '서버에서 갱신된 기본 패치',
          archetype: 'pipeline',
          cover: 'it-studio',
        },
      ],
    }
    const savedCalls: Array<{ id: string; toml: string }> = []
    let loadCount = 0
    const transport: PatchbayTransport = {
      loadSnapshot: async () => {
        loadCount += 1
        return ok(refreshedSnap)
      },
      savePatch: async (id, toml) => {
        savedCalls.push({ id, toml })
        return ok({ kind: 'saved', patch: { ...base.patches[0]!, id, toml } })
      },
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      saveGroup: async (input) => ok({
        kind: 'saved',
        group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
      }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
    }

    const { rerender } = render(
      h(PatchbayRack, {
        isAdmin: true,
        canWrite: true,
        initialSnapshot: base,
        refreshToken: 0,
        transport,
      }),
      { container },
    )

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-apply"]')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-popover-arch-goal"]') as HTMLButtonElement)
    })

    // Open role sheet, then trigger refresh while preview is active
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-sheet"]')).not.toBeNull()

    await act(async () => {
      rerender(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: base,
          refreshToken: 1,
          transport,
        }),
      )
    })
    await waitFor(() => {
      expect(loadCount).toBe(1)
    })

    // Preview & sheet are cleanly cleared; active selection restored to server patch (not bound to preset id)
    expect(container.querySelector('[data-testid="pb-preset-sheet"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-preset-apply"]')).toBeNull()
    const select = container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement
    expect(select.value).toBe(base.patches[0]!.id)
    expect(savedCalls).toHaveLength(0)
  })

  it('protects an existing same-ID patch by defaulting to nextUniqueSlug and only overwriting on explicit opt-in (P2-2)', async () => {
    const base = makeFixtureSnapshot()
    const existingPreset: PatchbayPatch = {
      ...base.patches[0]!,
      id: 'preset-it-studio',
      name: '운영자 커스텀 IT 패치',
    }
    const existingPresetCopy: PatchbayPatch = {
      ...base.patches[0]!,
      id: 'preset-it-studio-1',
      name: '복사본 1',
    }
    const snap: PatchbaySnapshot = {
      ...base,
      patches: [existingPreset, existingPresetCopy],
    }
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport: PatchbayTransport = {
      loadSnapshot: async () => ok(snap),
      savePatch: async (id, toml) => {
        savedCalls.push({ id, toml })
        const enabledMatch = /^enabled\s*=\s*(true|false)$/m.exec(toml)
        const nameMatch = /^name\s*=\s*"([^"]+)"$/m.exec(toml)
        return ok({
          kind: 'saved',
          patch: {
            ...findPatchbayPreset('preset-it-studio')!.patch,
            id,
            name: nameMatch?.[1] ?? id,
            enabled: enabledMatch ? enabledMatch[1] === 'true' : true,
            toml,
          },
        })
      },
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      saveGroup: async (input) => ok({
        kind: 'saved',
        group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
      }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
      setKeeperGroup: async (keeperName, groupId) => ok({ kind: 'updated', keeperName, groupId }),
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snap,
          transport,
        }),
        { container },
      )
    })

    // Preview preset-it-studio when preset-it-studio & preset-it-studio-1 already exist -> default saves to preset-it-studio-2
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-conflict-box"]')).not.toBeNull()
    expect((container.querySelector('[data-testid="pb-preset-mode-new"]') as HTMLInputElement).checked).toBe(true)
    expect(container.querySelector('[data-testid="pb-preset-conflict-box"]')?.textContent).toContain('preset-it-studio-2')

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('preset-it-studio-2')
    expect(savedCalls[0]!.toml).toContain('enabled = false')
    expect(savedCalls[0]!.toml).toContain('(사본)')
    // Existing preset-it-studio option remains preserved
    const opts = [...container.querySelectorAll('[data-testid="patchbay-patch-select"] option')].map((o) => o.textContent)
    expect(opts.some((t) => t?.includes('운영자 커스텀 IT 패치'))).toBe(true)

    // Re-open preset-it-studio: conflict mode resets to safe 'new'; explicitly opt into overwrite -> preserves the server disabled state
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    expect((container.querySelector('[data-testid="pb-preset-mode-new"]') as HTMLInputElement).checked).toBe(true)
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-mode-overwrite"]') as HTMLInputElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(2)
    })
    expect(savedCalls[1]!.id).toBe('preset-it-studio')
    expect(savedCalls[1]!.toml).toContain('enabled = false')
    expect(savedCalls[1]!.toml).not.toContain('(사본)')
  })

  it('preserves the server template disabled state when applying the same preset twice', async () => {
    const base = makeFixtureSnapshot()
    const snap: PatchbaySnapshot = { ...base, patches: [] }
    const snapshots: PatchbaySnapshot[] = []
    const transport: PatchbayTransport = {
      loadSnapshot: async () => ok(snap),
      savePatch: async (id, toml) => {
        const enabled = !/^enabled\s*=\s*false$/m.test(toml)
        const nameMatch = /^name\s*=\s*"([^"]+)"$/m.exec(toml)
        return ok({
          kind: 'saved',
          patch: {
            ...findPatchbayPreset('preset-it-studio')!.patch,
            id,
            name: nameMatch?.[1] ?? id,
            enabled,
            toml,
          },
        })
      },
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      saveGroup: async (input) => ok({
        kind: 'saved',
        group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
      }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
      setKeeperGroup: async (keeperName, groupId) => ok({ kind: 'updated', keeperName, groupId }),
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snap,
          transport,
          onSnapshotChange: (s) => { snapshots.push(s) },
        }),
        { container },
      )
    })

    // Both the original template and a duplicate start disabled.
    for (let i = 0; i < 2; i += 1) {
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
      })
      await waitFor(() => {
        expect(container.querySelector('[data-testid="pb-preset-sheet"]')).toBeNull()
      })
    }

    const latest = snapshots.at(-1)
    expect(latest).toBeDefined()
    if (!latest) return
    const first = latest.patches.find((p) => p.id === 'preset-it-studio')
    const copy = latest.patches.find((p) => p.id === 'preset-it-studio-1')
    expect(first?.enabled).toBe(false)
    expect(copy?.enabled).toBe(false)
    expect(copy?.name).toContain('(사본)')
    expect(latest.patches.filter((p) => p.enabled)).toHaveLength(0)
  })

  it('validates poster-<hex> slugs, round-trips TOML without operator_authority, and produces unique scoped SVG defs', async () => {
    expect(isPosterCoverSlug('poster-a1f3c2')).toBe(true)
    expect(isValidLaneCover('poster-a1f3c2')).toBe(true)
    expect(resolveLaneCoverSrc('poster-a1f3c2')).toBeNull()
    expect(isPosterCoverSlug('poster-')).toBe(false)
    expect(isPosterCoverSlug('poster-UPPER')).toBe(false)
    expect(isPosterCoverSlug('it-studio')).toBe(false)

    const r1 = nextPosterCoverSlug(null, 'lane:1', 101)
    const r2 = nextPosterCoverSlug(r1, 'lane:1', 102)
    expect(isPosterCoverSlug(r1)).toBe(true)
    expect(isPosterCoverSlug(r2)).toBe(true)
    expect(r1).not.toBe(r2)

    // Determinism & seed-driven variation
    expect(computePosterVariation('it-studio', r1)).toEqual(computePosterVariation('it-studio', r1))
    const varied = new Set(
      ['poster-000001', 'poster-1a2b3c', 'poster-9f8e7d', 'poster-44cc22', 'poster-deadbe'].map((s) =>
        JSON.stringify(computePosterVariation('data-prism', s)),
      ),
    )
    expect(varied.size).toBeGreaterThanOrEqual(4)

    const toml = renderPatchToml({
      id: 'poster-demo',
      name: '포스터 테스트',
      description: '',
      enabled: true,
      operatorAuthority: false,
      archetype: 'solo',
      cover: 'poster-a1f3c2',
      toml: '',
      walks: [],
      utilities: [],
      cables: [],
    })
    expect(toml).toContain('operator_authority = false')
    expect(toml).toContain('cover = "poster-a1f3c2"')

    // Two sibling tactile poster tiles have strictly distinct <defs> gradient IDs
    await act(async () => {
      render(
        h('div', null,
          h(LaneHeadTile, { archetype: 'pipeline', seed: 'tile-a', cover: 'poster-a1f3c2', size: 'flagship' }),
          h(LaneHeadTile, { archetype: 'pipeline', seed: 'tile-b', cover: 'poster-9f8e7d', size: 'pb-slim' }),
        ),
        { container },
      )
    })
    const gradIds = [...container.querySelectorAll('linearGradient, radialGradient')].map((el) => el.id)
    expect(gradIds.length).toBe(4)
    expect(new Set(gradIds).size).toBe(4)
  })

  it('syncs created groups and reassigned keepers into snapshot with applied count summary when savePatch fails mid-apply (P2-3)', async () => {
    const base = makeFixtureSnapshot()
    const snap: PatchbaySnapshot = {
      ...base,
      configuredKeeperNames: ['b-1', 'b-2'],
    }
    const createdGroupIds: string[] = []
    const assignedCalls: Array<{ keeperName: string; groupId: string | null }> = []
    const snapshots: PatchbaySnapshot[] = []
    let failSave = true
    let releaseSave!: () => void
    const saving = new Promise<void>((resolve) => { releaseSave = resolve })

    const transport: PatchbayTransport = {
      loadSnapshot: async () => ok(snap),
      saveGroup: async (input) => {
        createdGroupIds.push(input.id)
        return ok({
          kind: 'saved',
          group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
        })
      },
      setKeeperGroup: async (keeperName, groupId) => {
        assignedCalls.push({ keeperName, groupId })
        return ok({ kind: 'updated', keeperName, groupId })
      },
      savePatch: async (id, toml) => {
        if (failSave) {
          await saving
          return ok({ kind: 'storage_failure', reason: 'disk_full' })
        }
        return ok({ kind: 'saved', patch: { ...findPatchbayPreset('preset-it-studio')!.patch, id, toml } })
      },
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snap,
          transport,
          onSnapshotChange: (s) => { snapshots.push(s) },
        }),
        { container },
      )
    })

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    await toggleSeat(container, 'app-builders', 'b-1')
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })

    // Group and Keeper changes are committed before the final patch response.
    // Esc must not restore an editable patch underneath that response.
    const sheet = container.querySelector<HTMLElement>('[data-testid="pb-preset-sheet"]')!
    expect(container.querySelector<HTMLButtonElement>('[data-testid="pb-preset-sheet-submit"]')!.disabled).toBe(true)
    await act(async () => { fireEvent.keyDown(document.body, { key: 'Escape' }) })
    expect(sheet.isConnected).toBe(true)
    expect(sheet.contains(document.activeElement)).toBe(true)
    await act(async () => { releaseSave() })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="pb-preset-sheet-error"]')).not.toBeNull()
    })
    const errText = container.querySelector('[data-testid="pb-preset-sheet-error"]')?.textContent ?? ''
    expect(errText).toContain('disk_full')
    expect(errText).toContain(storageFailureMessage('disk_full'))
    expect(errText).toContain('그룹 생성 3개')
    expect(errText).toContain('Keeper 배정 1명')

    // Snapshot was updated with the newly created groups and reassigned keeper b-1
    const synced = snapshots.at(-1)
    expect(synced).toBeDefined()
    if (!synced) return
    const appBuilders = synced.groups.find((g) => g.id === 'app-builders')
    expect(appBuilders?.members.map((m) => m.name)).toContain('b-1')
    const oldBuilders = synced.groups.find((g) => g.id === 'builders')
    expect(oldBuilders?.members.map((m) => m.name)).not.toContain('b-1')

    // Retrying skips already-created groups and already-assigned keeper b-1
    failSave = false
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="pb-preset-sheet"]')).toBeNull()
    })
    expect(createdGroupIds).toHaveLength(3)
    expect(assignedCalls).toHaveLength(1)
    expect(document.activeElement).toBe(container.querySelector('[data-testid="patchbay-patch-select"]'))
  })

  it('supports credit-aware AI cover generation: success, unavailable circuit-breaker fallback, quiet unavailable mode, transient retry, and draft-switch guard', async () => {
    const attUrl = `/api/v1/attachments/att_${'a'.repeat(64)}`
    const savedCalls: Array<{ id: string; toml: string }> = []
    const base = makeFixtureSnapshot()

    // (a) aiCoverAvailable = false -> quiet status, zero AI button rendered
    const quietSnap: PatchbaySnapshot = { ...base, aiCoverAvailable: false }
    const quietTransport: PatchbayTransport = {
      loadSnapshot: async () => ok(quietSnap),
      savePatch: async (id, toml) => ok({ kind: 'saved', patch: { ...base.patches[0]!, id, toml } }),
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      saveGroup: async (input) => ok({ kind: 'saved', group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null } }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
      generateLaneCover: async () => ok({ kind: 'generated', coverUrl: attUrl, runtimeId: 'gemini-image' }),
    }
    const { unmount: unmountQuiet } = render(
      h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: quietSnap, transport: quietTransport }),
      { container },
    )
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="lane-head-ai-generate"]')).toBeNull()
    expect(container.querySelector('[data-testid="lane-head-ai-status"]')?.textContent).toBe(AI_COVER_UNAVAILABLE_STATUS)
    unmountQuiet()

    // (b) aiCoverAvailable = true + success -> sets cover to /api/v1/attachments/att_... and saves in TOML
    //     followed by `unavailable` -> trips session circuit breaker & shows non-blocking note!
    vi.spyOn(globalThis, 'fetch').mockResolvedValue(
      new Response(new Uint8Array([0x89, 0x50, 0x4e, 0x47]), {
        status: 200,
        headers: { 'content-type': 'image/png' },
      }),
    )
    const liveContainer = document.createElement('div')
    document.body.appendChild(liveContainer)
    let callIdx = 0
    const liveSnap: PatchbaySnapshot = { ...base, aiCoverAvailable: true }
    const liveTransport: PatchbayTransport = {
      ...quietTransport,
      loadSnapshot: async () => ok(liveSnap),
      savePatch: async (id, toml) => {
        savedCalls.push({ id, toml })
        return ok({ kind: 'saved', patch: { ...base.patches[0]!, id, toml, cover: attUrl } })
      },
      generateLaneCover: async () => {
        callIdx += 1
        if (callIdx === 1) {
          return ok({ kind: 'generated', coverUrl: attUrl, runtimeId: 'gemini-image' })
        }
        return ok({ kind: 'unavailable', reason: 'painter.paint: the API key file is missing' })
      },
    }
    try {
      await act(async () => {
        render(
          h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: liveSnap, transport: liveTransport }),
          { container: liveContainer },
        )
      })
      await act(async () => {
        fireEvent.click(liveContainer.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
      })
      const genBtn = liveContainer.querySelector('[data-testid="lane-head-ai-generate"]') as HTMLButtonElement
      expect(genBtn).not.toBeNull()
      await act(async () => {
        fireEvent.click(genBtn)
      })
      await waitFor(() => {
        expect(callIdx).toBe(1)
      })
      await act(async () => {
        fireEvent.click(liveContainer.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
      })
      await waitFor(() => {
        expect(savedCalls).toHaveLength(1)
      })
      expect(savedCalls[0]!.toml).toContain(`cover = "${attUrl}"`)
      expect(savedCalls[0]!.toml).toContain('operator_authority = false')

      if (liveContainer.querySelector('[data-testid="pb-lane-head-popover"]') === null) {
        await act(async () => {
          fireEvent.click(liveContainer.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
        })
      }
      // Second click hits `unavailable` -> trips session circuit breaker cleanly
      await act(async () => {
        fireEvent.click(liveContainer.querySelector('[data-testid="lane-head-ai-generate"]') as HTMLButtonElement)
      })
      await waitFor(() => {
        expect(isAiCoverQuotaExhausted()).toBe(true)
      })
      expect(liveContainer.querySelector('[data-testid="lane-head-ai-generate"]')).toBeNull()
      expect(liveContainer.querySelector('[data-testid="lane-head-ai-note"]')?.textContent)
        .toBe(`${AI_COVER_EXHAUSTED_NOTE}: painter.paint: the API key file is missing`)
    } finally {
      liveContainer.remove()
    }

    // (c1) Transient transport error (!res.ok) shows error note without tripping
    //      the session quota circuit breaker, so manual retry succeeds.
    resetAiCoverSessionForTest()
    const retryContainer = document.createElement('div')
    document.body.appendChild(retryContainer)
    let retryCalls = 0
    const retryTransport: PatchbayTransport = {
      ...liveTransport,
      generateLaneCover: async () => {
        retryCalls += 1
        if (retryCalls === 1) {
          return err({
            kind: 'network',
            status: 503,
            code: null,
            message: 'network timeout',
            retryable: true,
          })
        }
        return ok({ kind: 'generated', coverUrl: attUrl, runtimeId: 'gemini-image' })
      },
    }
    try {
      await act(async () => {
        render(
          h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: liveSnap, transport: retryTransport }),
          { container: retryContainer },
        )
      })
      await act(async () => {
        fireEvent.click(retryContainer.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
      })
      await act(async () => {
        fireEvent.click(retryContainer.querySelector('[data-testid="lane-head-ai-generate"]') as HTMLButtonElement)
      })
      await waitFor(() => {
        expect(retryContainer.querySelector('[data-testid="lane-head-ai-note"]')?.textContent).toBe('network timeout')
      })
      expect(isAiCoverQuotaExhausted()).toBe(false)
      const retryBtn = retryContainer.querySelector('[data-testid="lane-head-ai-generate"]') as HTMLButtonElement | null
      expect(retryBtn).not.toBeNull()
      expect(retryBtn?.disabled).toBe(false)
      await act(async () => {
        fireEvent.click(retryBtn!)
      })
      await waitFor(() => {
        expect(retryCalls).toBe(2)
      })
      expect(isAiCoverQuotaExhausted()).toBe(false)
    } finally {
      retryContainer.remove()
    }

    // (c2) Switching to another patch draft while generateLaneCover is in flight
    //      neither dirties the new draft nor fires the success toast.
    resetAiCoverSessionForTest()
    // The scenarios above left an unsaved patch behind, and a rack that opens
    // with one asks before another patch replaces it. This scenario is about a
    // rack with nothing unsaved.
    forgetUnsavedPatch()
    const switchContainer = document.createElement('div')
    document.body.appendChild(switchContainer)
    let resolveDeferred!: (value: Awaited<ReturnType<NonNullable<PatchbayTransport['generateLaneCover']>>>) => void
    const deferredGen = new Promise<Awaited<ReturnType<NonNullable<PatchbayTransport['generateLaneCover']>>>>((resolve) => {
      resolveDeferred = resolve
    })
    const patchAlpha = { ...base.patches[0]!, id: 'p-alpha', name: 'Alpha', cover: null }
    const patchBeta = { ...base.patches[0]!, id: 'p-beta', name: 'Beta', cover: null }
    const twoPatchSnap: PatchbaySnapshot = {
      ...base,
      aiCoverAvailable: true,
      patches: [patchAlpha, patchBeta],
    }
    let switchGenCalls = 0
    const switchTransport: PatchbayTransport = {
      ...liveTransport,
      loadSnapshot: async () => ok(twoPatchSnap),
      generateLaneCover: () => {
        switchGenCalls += 1
        return deferredGen
      },
    }
    try {
      await act(async () => {
        render(
          h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: twoPatchSnap, transport: switchTransport }),
          { container: switchContainer },
        )
      })
      // P2 regression: PatchbayRack never triggers generateLaneCover automatically on mount.
      expect(switchGenCalls).toBe(0)
      await act(async () => {
        fireEvent.click(switchContainer.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
      })
      // Toasts expire after a few seconds and the shell keeps only the last few, so the check reads the
      // toasts pushed after this point instead of comparing how many are on screen.
      const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
      await act(async () => {
        fireEvent.click(switchContainer.querySelector('[data-testid="lane-head-ai-generate"]') as HTMLButtonElement)
      })
      await act(async () => {
        const select = switchContainer.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement
        fireEvent.change(select, { target: { value: 'p-beta' } })
      })
      await act(async () => {
        resolveDeferred(ok({ kind: 'generated', coverUrl: attUrl, runtimeId: 'gemini-image' }))
        await Promise.resolve()
      })
      // p-beta opens in 보기. A cover written into it would show 「저장 안 한 변경」 and its save button.
      expect(switchContainer.querySelector('[data-testid="patchbay-unsaved-tag"]')).toBeNull()
      expect(switchContainer.querySelector('[data-testid="patchbay-save-btn"]')).toBeNull()
      expect(switchContainer.querySelector('[data-testid="lane-head-ai-note"]')).toBeNull()
      expect(shellToasts.peek().filter((t) => t.id > toastMark && t.message.includes('AI 커버가 생성되었습니다'))).toEqual([])
    } finally {
      switchContainer.remove()
    }
  })

  it('decodes Mutation.generateLaneCover closed union via POST /graphql', async () => {
    const attUrl = `/api/v1/attachments/att_${'b'.repeat(64)}`
    vi.spyOn(globalThis, 'fetch')
      .mockImplementationOnce(async () =>
        new Response(
          JSON.stringify({
            data: {
              generateLaneCover: {
                __typename: 'GenerateLaneCoverSuccess',
                coverUrl: attUrl,
                runtimeId: 'gemini-image',
              },
            },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } },
        ),
      )
      .mockImplementationOnce(async () =>
        new Response(
          JSON.stringify({
            data: {
              generateLaneCover: {
                __typename: 'LaneCoverGeneratorUnavailable',
                reason: 'no_image_generator_available',
              },
            },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } },
        ),
      )

    const okRes = await defaultPatchbayTransport.generateLaneCover!({
      title: '릴리스 캠페인',
      archetype: 'goal',
    })
    expect(okRes.ok).toBe(true)
    if (okRes.ok) {
      expect(okRes.value).toEqual({ kind: 'generated', coverUrl: attUrl, runtimeId: 'gemini-image' })
    }
    const unavailRes = await defaultPatchbayTransport.generateLaneCover!({
      title: '릴리스 캠페인',
      archetype: null,
    })
    expect(unavailRes.ok).toBe(true)
    if (unavailRes.ok) {
      expect(unavailRes.value).toEqual({ kind: 'unavailable', reason: 'no_image_generator_available' })
    }
  })
})
