import { describe, expect, it } from 'vitest'
import { validatePatchSlug } from '../../lib/patchbay-slug'
import {
  canConnectJacks,
  patchRequiresOperatorAuthority,
  renderPatchToml,
  type PatchbayCable,
  type PatchbayGroup,
  type PatchbayGroupCheck,
  type PatchbayTemplate,
} from '../../patchbay/patchbay-model'
import { PATCHBAY_WALKTHROUGH_TRACKS, buildWalkthroughSandboxGroups } from './patchbay-walkthrough'
import { resolvePatchbayPresets, buildPresetPreviewGroups } from './patchbay-presets'
import { PATCHBAY_PRESETS, findPatchbayPreset, shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
import { traceSignalFlow } from './patchbay-signal-flow'

describe('patchbay-presets cartridge invariants', () => {
  it('lists the server templates that carry a card, in card order and then by id, with their roles', () => {
    expect(resolvePatchbayPresets([])).toEqual([])
    const template = shippedPresetTemplates[0]!
    const withCard = (templateId: string, order: number): PatchbayTemplate =>
      ({ ...template, templateId, card: { ...template.card!, order } })
    const presets = resolvePatchbayPresets([
      withCard('c', 2),
      { ...template, templateId: 'plain', card: null },
      withCard('b', 1),
      withCard('a', 2),
    ])
    expect(presets.map((preset) => [preset.id, preset.order])).toEqual([['b', 1], ['a', 2], ['c', 2]])
    expect(presets[0]?.patch).toBe(template.patch)
    expect(presets[0]?.groups).toBe(template.groups)
    expect(presets[0]?.shortLabel).toBe(template.card!.shortLabel)
  })

  it('validates every shipped preset: valid non-cyclic cables, canonical TOML, operator_authority only where the parts need it, and cycle-safe signal flow', () => {
    const seenArchetypes = new Set<string>()
    const seenCovers = new Set<string>()

    for (const preset of PATCHBAY_PRESETS) {
      seenArchetypes.add(preset.patch.archetype ?? '')
      seenCovers.add(preset.patch.cover ?? '')
      expect(preset.summary.trim().length).toBeGreaterThan(0)
      expect(findPatchbayPreset(preset.id)?.id).toBe(preset.id)
      expect(validatePatchSlug(preset.patch.id)).toBe(true)
      // The server refuses a patch with walks, judges or a port that acts for a Keeper without it; no other preset asks.
      const needsAuthority = patchRequiresOperatorAuthority({ ...preset.patch, operatorAuthority: false })
      expect(preset.patch.operatorAuthority, preset.id).toBe(needsAuthority)
      expect(preset.patch.cables.length, preset.id).toBeGreaterThan(0)

      const prior: PatchbayCable[] = []
      for (const cable of preset.patch.cables) {
        expect(validatePatchSlug(cable.id)).toBe(true)
        expect(
          canConnectJacks(cable.fromJack, cable.toJack, preset.patch.utilities, prior),
          `${preset.id}/${cable.id}: ${cable.fromJack} -> ${cable.toJack}`,
        ).toEqual({ ok: true })
        // The engine refreshes an add-on at once and never reads the cable's wake for in.refresh.
        if (cable.toJack.endsWith('.in.refresh')) expect(cable.wake).toBe('NOW')
        prior.push(cable)
      }

      const toml = renderPatchToml(preset.patch)
      const header = toml.split('[[')[0] ?? ''
      expect(header).not.toMatch(/^id = /m)
      expect(header).toContain(`operator_authority = ${needsAuthority}`)

      const preview = buildPresetPreviewGroups(preset, [])
      expect(preview.groups).toHaveLength(preset.groups.length)
      expect(preview.roleByGroupId.size).toBe(preset.groups.length)

      // Signal wave terminates safely across feedback loops.
      const firstFrom = preset.patch.cables[0]!.fromJack
      const wave = traceSignalFlow(firstFrom, preset.patch.cables, preset.patch.utilities, {
        gateContext: { groups: preview.groups },
      })
      expect(wave.hops.length).toBeGreaterThanOrEqual(1)
    }

    // A preset cannot name a workspace Goal, so none carries the goal kind.
    expect(seenArchetypes).toEqual(new Set(['solo', 'watch', 'pipeline']))
    // Every built-in cover is on a preset.
    expect(seenCovers.size).toBe(12)
  })
})

describe('preset previews', () => {
  it('draws a group the server lacks empty and names it, and keeps a stored group as it is', () => {
    const preset = findPatchbayPreset('preset-starter-handoff')!
    const stored: PatchbayGroup = {
      id: 'builders',
      name: 'stored builders',
      description: 'd',
      instructions: '',
      goals: [],
      members: [{ name: 'real-dev-1', status: 'BUSY' }],
      requiredIdentities: [],
      outJacks: [],
      checks: [],
      checkRuns: null,
    }
    const preview = buildPresetPreviewGroups(preset, [stored])
    const builders = preview.groups.find((g) => g.id === 'builders')!
    const reviewers = preview.groups.find((g) => g.id === 'reviewers')!
    expect(builders.members).toEqual([{ name: 'real-dev-1', status: 'BUSY' }])
    expect(reviewers.members).toEqual([])
    expect([...preview.previewOnlyGroupIds]).toEqual(['reviewers'])
  })

  it('keeps a stored group with no members as the stored group', () => {
    const preset = findPatchbayPreset('preset-starter-handoff')!
    const empty: PatchbayGroup = {
      id: 'builders',
      name: 'empty builders',
      description: 'd',
      instructions: 'stored instructions',
      goals: [],
      members: [],
      requiredIdentities: [],
      outJacks: [],
      checks: [],
      checkRuns: null,
    }
    const preview = buildPresetPreviewGroups(preset, [empty])
    expect(preview.groups.find((g) => g.id === 'builders')?.instructions).toBe('stored instructions')
    expect(preview.previewOnlyGroupIds.has('builders')).toBe(false)
  })

  it('gives a preview group the server lacks the checks the template defines, so the rack offers their jacks, and keeps a stored group\'s own', () => {
    const preset = findPatchbayPreset('preset-starter-handoff')!
    const shipped: PatchbayGroupCheck = {
      name: 'page',
      runner: null,
      harnessSha256: null,
      timeoutSec: null,
      argv: ['sh', 'check.sh'],
      steps: ['render'],
    }
    const carrying = { ...preset, groups: preset.groups.map((group) => ({ ...group, checks: [shipped] })) }
    const [first, second] = carrying.groups
    const stored: PatchbayGroup = {
      id: first!.id,
      name: 'stored',
      description: '',
      instructions: '',
      goals: [],
      members: [],
      requiredIdentities: [],
      outJacks: [],
      checks: [],
      checkRuns: null,
    }
    const preview = buildPresetPreviewGroups(carrying, [stored])
    expect(preview.groups.find((g) => g.id === first!.id)?.checks).toEqual([])
    expect(preview.groups.find((g) => g.id === second!.id)?.checks).toEqual([shipped])
  })
})

describe('walkthrough sandbox groups', () => {
  it('draws every group the server lacks empty, names it, and keeps a stored group as it is', () => {
    for (const track of PATCHBAY_WALKTHROUGH_TRACKS) {
      const none = buildWalkthroughSandboxGroups(track, [])
      expect(none.groups).toHaveLength(track.groups.length)
      expect(none.groups.every((g) => g.members.length === 0)).toBe(true)
      expect([...none.previewOnlyGroupIds].sort()).toEqual(track.groups.map((g) => g.id).sort())

      const first = track.groups[0]!
      const stored: PatchbayGroup = {
        id: first.id,
        name: 'stored',
        description: '',
        instructions: '',
        goals: [],
        members: [{ name: 'real-dev-1', status: 'BUSY' }],
        requiredIdentities: [],
        outJacks: [],
        checks: [],
        checkRuns: null,
      }
      const some = buildWalkthroughSandboxGroups(track, [stored])
      expect(some.groups.find((g) => g.id === first.id)?.members).toEqual(stored.members)
      expect(some.previewOnlyGroupIds.has(first.id)).toBe(false)
      expect(some.roleByGroupId.get(first.id)).toBe(first.role)
    }
  })

  it('keeps a stored group with no members as the stored group, with its own name', () => {
    const track = PATCHBAY_WALKTHROUGH_TRACKS[0]!
    const first = track.groups[0]!
    const empty: PatchbayGroup = {
      id: first.id,
      name: 'stored name',
      description: '',
      instructions: '',
      goals: [],
      members: [],
      requiredIdentities: [],
      outJacks: [],
      checks: [],
      checkRuns: null,
    }
    const built = buildWalkthroughSandboxGroups(track, [empty])
    const group = built.groups.find((g) => g.id === first.id)!
    expect(group.name).toBe('stored name')
    expect(group.instructions).toBe(first.instructions)
    expect(built.previewOnlyGroupIds.has(first.id)).toBe(false)
  })
})
