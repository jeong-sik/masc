import { parse as parseToml } from 'smol-toml'
import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, waitFor, within } from '@testing-library/react'
import { ok } from '../../lib/result'
import { resourceCache } from '../../core/resource-cache'
import * as addonAddress from '../runtime/addon-address'
import { LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from '../runtime/types'
import type { PatchbayCable, PatchbayPatch, PatchbayTemplate } from '../../patchbay/patchbay-model'
import { findPatchbayPreset, shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import {
  blankRackSnapshot,
  container,
  makeMockTransport,
  mountRack,
  q,
  setUpRack,
  toggleSeat,
} from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('applying a preset to an installation', () => {
  setUpRack()

  // A running installation whose worker exports no tool the template's groups use: the binding
  // reads outputs, never a package's tools or names. `studio-broken` is never rung.
  type BindingSetup = { readonly target?: PatchbayPatch; readonly presetId: string; readonly templates: readonly PatchbayTemplate[]; readonly outputs: readonly string[] }
  const STUDIO = { panel: 'addon:radio/radio.out.studio-discuss', editors: 'addon:radio/radio.out.studio-check' }
  // The tests bring their own template, so that a shipped one can change without them.
  const shipped = findPatchbayPreset('preset-it-studio')!
  const studio: PatchbayTemplate = {
    templateId: 'preset-bound-studio',
    card: { order: 12, category: 'pipeline', shortLabel: '출력을 골라 묶기', summary: '고른 설치의 출력에 그룹을 묶습니다.',
      outputBinding: 'chosen_installation' },
    groups: ['studio-editors', 'studio-hosts', 'studio-panel'].map(id => ({ ...shipped.groups[0]!, id, name: id, checks: [] })),
    patch: { ...shipped.patch, id: 'preset-bound-studio', utilities: [], walks: [],
      cables: [['floor', 'hosts'], ['discuss', 'panel'], ['check', 'editors']].map(([output, group]) => ({
        ...shipped.patch.cables[0]!, id: `cue-${output}`, fromJack: `addon:radio/radio.out.studio-${output}`,
        toJack: `group:studio-${group}.in.dispatch_one`, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null })) },
  }
  const STUDIO_SETUP: BindingSetup = {
    presetId: studio.templateId,
    templates: [studio],
    outputs: ['studio-check', 'studio-outdoors', 'studio-broken', 'studio-unknown', 'script_review'],
  }
  async function mountBindingSheet(viewDraft?: PatchbayTransport['viewDraft'], setup: BindingSetup = STUDIO_SETUP) {
    const saved: Array<{ id: string; toml: string }> = []
    const { outputs, templates } = setup
    // A stopped apply reads the server again. The preset stays on the rack only while the server still lists it.
    const transport = { ...makeMockTransport(saved), viewDraft,
      loadSnapshot: vi.fn(async () => ok({ ...makeFixtureSnapshot(), templates })) }
    const inventory: LaneAddonsPayload = {
      rows: [], coverage: [],
      configuration: { directory: '', complete: true, issues: [], declarations: [{
        id: 'festival', run_id: 'east', source_path: '', enabled: true, title: null, ui_category: 'voice_media',
        instance_id: 'running', source_revision: 'v1', desired_revision: 'v1',
        application: { kind: 'applied', instance_id: 'running' },
      }] },
      instances: [{
        instance_id: 'running', incarnation: 'first', addon_id: 'festival', run_id: 'east', title: 'FM',
        revision: 'v1', phase: { kind: 'attached' }, runtime_presence: 'live', stopping: false, action_schema: null,
        observation_seq: 1, rows_count: 0, package: { id: 'festival', ui_category: 'voice_media', exported_tools: [] },
      }],
    }
    const publish = (data: LaneAddonsPayload) =>
      resourceCache.fetch(LANE_ADDONS_CACHE_KEY, async () => ok(data), { reason: 'manual' })
    vi.spyOn(addonAddress, 'readLaneAddons').mockImplementation(() => publish(inventory))
    const snapshot = blankRackSnapshot()
    await mountRack({ ...snapshot, patches: setup.target ? [setup.target] : snapshot.patches,
      templates, availableAddons: [{
      runId: 'east', installationId: 'festival', outputs, actions: [], inPorts: [], outPorts: outputs,
      outJacks: outputs.map(id => ({ jack: `addon:east/festival.out.${id}`, produced: id !== 'studio-broken' })),
    }] }, { transport, personalKeepers: new Set(['r-2']) })
    for (const id of ['pb-preset-menu-btn', `pb-preset-${setup.presetId}`, 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const submit = () => q('pb-preset-sheet-submit') as HTMLButtonElement
    const panel = within(container.querySelector<HTMLElement>('[aria-label="Add-on 출력 연결"]')!)
    /** Gives one of the installation's outputs the place of one of the template's, or of none. */
    const seatOutput = (output: string, jack: string) =>
      fireEvent.change(panel.getByLabelText(output), { target: { value: jack } })
    const selectInstallation = () => {
      const installation = panel.getByRole('combobox', { name: '설치' }) as HTMLSelectElement
      fireEvent.change(installation, { target: { value: installation.options[1]!.value } })
    }
    return { submit, selectInstallation, seatOutput, panel, publish, inventory, transport, saved }
  }

  it('previews only the installation outputs selected for the patch that 적용 saves', async () => {
    const asked: Array<{ id: string; toml: string }> = []
    const { selectInstallation, submit, seatOutput, saved } = await mountBindingSheet(async (id, toml) => {
      asked.push({ id, toml })
      if (!toml.includes('addon:east/festival.out.studio-outdoors')) {
        return ok({ kind: 'validation_failure', reason: 'not the chosen output' })
      }
      return ok({ kind: 'viewed', patch: {
        ...studio.patch,
        cables: [{ ...studio.patch.cables[0]!, id: 'studio-outdoors',
          fromJack: 'addon:east/festival.out.studio-outdoors', toJack: 'group:studio-panel.in.dispatch_one' }],
        layout: {
          bays: [
            { index: 0, bayId: 'source', title: '1단', pinned: false, modules: [{ address: 'addon:east/festival', kind: 'ADDON', slotIndex: 0 }] },
            { index: 1, bayId: 'target', title: '2단', pinned: false, modules: [{ address: 'group:studio-panel', kind: 'GROUP', slotIndex: 0 }] },
          ],
          cables: [{ cableId: 'studio-outdoors', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
        },
      } })
    })
    const fold = q('pb-preset-diagram') as HTMLDetailsElement
    await act(async () => {
      fold.open = true
      fireEvent(fold, new Event('toggle'))
    })
    expect(asked).toEqual([])
    selectInstallation()
    await waitFor(() => expect(asked.at(-1)?.toml).toContain('addon:east/festival.out.studio-check'))
    seatOutput('studio-check', '')
    expect(fold.querySelector('[data-testid="pele-canvas"]')).toBeNull()
    seatOutput('studio-outdoors', STUDIO.panel)
    await waitFor(() => expect(fold.querySelector('.pc-src')?.textContent).toContain('festival'))
    expect(fold.querySelector('.pc-src')?.textContent).toContain('studio-panel')
    expect(asked).toHaveLength(2)
    await act(async () => { fireEvent.click(submit()) })
    expect(saved).toEqual([asked[1]])
    act(() => { resourceCache.clearAll() })
  })

  it.each(['copy', 'overwrite'])('combines only the selected Add-on preset rules on %s', async mode => {
    const retained = { keeper: 'host', writers: ['guest', 'web'], ask: ['persists', 'hands_off'] }
    const added = { keeper: 'host', writers: ['web'], ask: ['runs_code'] }
    const duplicate = { keeper: 'host', writers: ['web', 'guest'], ask: ['hands_off', 'persists'] }
    const template = { ...studio, patch: { ...studio.patch, outsideText: [added, duplicate] } }
    const toolCable: PatchbayCable = { ...studio.patch.cables[0]!,
      fromJack: 'keeper:host.out.tool_input', toJack: 'keeper:host.in.tool_run', judge: 'post-check' }
    const target = { ...studio.patch, revision: 'bound-base', enabled: true, cables: [...studio.patch.cables.slice(1), toolCable],
      judges: [{ id: 'post-check', order: null, instructions: 'Stop a wrong post.' }],
      outsideText: [retained, { keeper: 'separate', writers: ['guest'], ask: ['writes_outside'] }] }
    const { selectInstallation, submit, saved, transport } = await mountBindingSheet(
      undefined, { ...STUDIO_SETUP, templates: [template], target },
    )
    selectInstallation()
    if (mode === 'overwrite') await act(async () => { fireEvent.click(q('pb-preset-mode-overwrite')!) })
    const summary = q('pb-preset-approval')?.textContent
    const judgesOff = q('pb-preset-judges-off')
    await act(async () => { fireEvent.click(submit()) })
    expect(saved).toHaveLength(1)
    const toml = saved[0]!.toml
    expect(toml).toContain('addon:east/festival.out.studio-check')
    expect(toml).toContain('ask = ["runs_code"]')
    expect(toml).toContain('enabled = false')
    const revision = vi.mocked(transport.savePatch).mock.calls[0]![3]
    if (mode === 'overwrite') {
      expect(revision).toBe('bound-base')
      expect(toml).toContain('ask = ["persists", "hands_off"]')
      expect(toml).toContain('keeper = "separate"')
      expect(toml).toContain('[[judges]]\nid = "post-check"')
      // The judge judges nothing without the cable that takes the calls to it.
      expect(toml).toContain('from = "keeper:host.out.tool_input"')
      expect(toml).toContain('judge = "post-check"')
      const cableIds = [...toml.matchAll(/\[\[cables\]\]\nid = "([^"]+)"/gu)].map(([, id]) => id)
      expect(cableIds).toHaveLength(new Set(cableIds).size)
      expect(judgesOff?.textContent).toContain('심판이 도구 호출을 판정하지 않습니다')
      expect(toml.match(/\[\[outside_text\]\]/gu)).toHaveLength(3)
      expect(summary).toContain('separate')
      expect(summary).toContain('기존 승인 규칙도 적용되지 않습니다')
    } else {
      expect(revision).toBeUndefined()
      expect(toml).not.toContain('separate')
      expect(toml).not.toContain('[[judges]]')
      expect(toml).not.toContain('tool_input')
      expect(judgesOff).toBeNull()
      expect(toml.match(/\[\[outside_text\]\]/gu)).toHaveLength(2)
      expect(summary).not.toContain('separate')
    }
    expect(summary).toContain('코드 실행')
    act(() => { resourceCache.clearAll() })
  })

  it('saves one cable for the tool calls of a Keeper and names the judge that the preset replaces', async () => {
    const toolCable = (keeper: string, whenFilter: string): PatchbayCable => ({ ...studio.patch.cables[0]!, id: `judged-${keeper}`,
      fromJack: `keeper:${keeper}.out.tool_input`, toJack: `keeper:${keeper}.in.tool_run`, whenFilter, judge: 'post-check' })
    const judge = (id: string, instructions: string) => ({ id, order: null, instructions })
    const template = { ...studio, patch: { ...studio.patch,
      cables: [...studio.patch.cables, toolCable('host', 'effect:runs_code'), toolCable('editor', 'any')],
      judges: [judge('post-check', 'Stop a command.'), judge('same', 'Stop nothing.')] } }
    const target = { ...studio.patch, revision: 'bound-base', enabled: true,
      cables: [toolCable('host', 'effect:answers_here'), toolCable('guest', 'effect:answers_here'), toolCable('editor', 'any')],
      judges: [judge('post-check', 'Stop a wrong post.'), judge('same', 'Stop nothing.')] }
    const { selectInstallation, submit, saved } = await mountBindingSheet(
      undefined, { ...STUDIO_SETUP, templates: [template], target },
    )
    selectInstallation()
    expect(q('pb-preset-judges-replaced')).toBeNull()
    await act(async () => { fireEvent.click(q('pb-preset-mode-overwrite')!) })
    const replaced = q('pb-preset-judges-replaced')?.textContent
    const replacedCables = q('pb-preset-tool-cables-replaced')?.textContent
    await act(async () => { fireEvent.click(submit()) })
    const toml = saved[0]!.toml
    expect(toml.match(/from = "keeper:host\.out\.tool_input"/gu)).toHaveLength(1)
    expect(toml).toContain('when = "effect:runs_code"')
    expect(toml).toContain('from = "keeper:guest.out.tool_input"')
    expect(toml.match(/\[\[judges\]\]/gu)).toHaveLength(2)
    expect(toml).toContain('Stop a command.')
    expect(replaced).toContain('post-check')
    expect(replaced).not.toContain('same')
    expect(replacedCables).toContain('host')
    expect(replacedCables).not.toContain('guest')
    expect(replacedCables).not.toContain('editor')
    act(() => { resourceCache.clearAll() })
  })

  it.each([
    { before: 'approval_clear', after: null },
    { before: null, after: 'approval_clear' },
  ])('names the Keeper whose gate changes from $before to $after, ignoring the order of effects', async ({ before, after }) => {
    const cable = (keeper: string, gate: string | null, whenFilter: string): PatchbayCable => ({
      ...studio.patch.cables[0]!, id: `judged-${keeper}`, judge: 'post-check', gate, whenFilter,
      fromJack: `keeper:${keeper}.out.tool_input`, toJack: `keeper:${keeper}.in.tool_run`,
    })
    const judges = [{ id: 'post-check', order: null, instructions: 'Stop a wrong post.' }]
    const template = { ...studio, patch: { ...studio.patch, judges, cables: [...studio.patch.cables,
      cable('host', after, 'any'), cable('editor', null, 'effect:runs_code,answers_here')] } }
    const target = { ...studio.patch, revision: 'bound-base', judges, cables: [
      cable('host', before, 'any'), cable('editor', null, 'effect:answers_here,runs_code')] }
    const { selectInstallation, submit, saved } = await mountBindingSheet(
      undefined, { ...STUDIO_SETUP, templates: [template], target },
    )
    selectInstallation()
    const replacements = () => q('pb-preset-tool-cables-replaced')
    expect(replacements()).toBeNull()
    await act(async () => { fireEvent.click(q('pb-preset-mode-overwrite')!) })
    const named = replacements()?.textContent
    await act(async () => { fireEvent.click(submit()) })
    const { cables } = parseToml(saved[0]!.toml)
    const host = { from: 'keeper:host.out.tool_input' }
    expect(cables).toContainEqual(expect.objectContaining(host))
    if (after === null) {
      expect(cables).not.toContainEqual(expect.objectContaining({ ...host, gate: expect.anything() }))
    } else {
      expect(cables).toContainEqual(expect.objectContaining({ ...host, gate: after }))
    }
    expect(named).toContain('host')
    expect(named).not.toContain('editor')
    act(() => { resourceCache.clearAll() })
  })

  it('creates a disabled patch with its own tool cable when no patch has the preset id', async () => {
    const toolCable: PatchbayCable = { ...studio.patch.cables[0]!, id: 'judged',
      fromJack: 'keeper:host.out.tool_input', toJack: 'keeper:host.in.tool_run', judge: 'post-check' }
    const template = { ...studio, patch: { ...studio.patch, cables: [...studio.patch.cables, toolCable],
      judges: [{ id: 'post-check', order: null, instructions: 'Stop a wrong post.' }] } }
    const { selectInstallation, submit, saved, transport } = await mountBindingSheet(undefined, { ...STUDIO_SETUP, templates: [template] })
    selectInstallation()
    expect(q('pb-preset-judges-off')).not.toBeNull()
    expect(q('pb-preset-tool-cables-replaced')).toBeNull()
    await act(async () => { fireEvent.click(submit()) })
    const { toml } = saved[0]!
    expect(transport.savePatch).toHaveBeenCalledWith(studio.templateId, toml, true, undefined)
    expect(parseToml(toml)).toMatchObject({
      patch: { enabled: false },
      cables: expect.arrayContaining([expect.objectContaining({ from: toolCable.fromJack, judge: toolCable.judge })]),
    })
    act(() => { resourceCache.clearAll() })
  })

  it('binds an output by its id alone and keeps the template cables that do not start at an Add-on', async () => {
    const editors = studio.patch.cables.find(cable => cable.toJack === 'group:studio-editors.in.dispatch_one')!
    const handoff = { ...editors, id: 'handoff', fromJack: 'domain:tasks.out.task_submitted', toJack: 'keeper:coordinator.in.inbox' }
    const template: PatchbayTemplate = {
      ...studio,
      templateId: 'preset-chosen-sample',
      patch: { ...studio.patch, id: 'preset-chosen-sample', cables: [{ ...editors, fromJack: 'addon:sample/sample.out.alpha' }, handoff] },
    }
    const { submit, selectInstallation, panel, saved } = await mountBindingSheet(undefined,
      { presetId: 'preset-chosen-sample', templates: [template], outputs: ['alpha', 'beta'] })
    selectInstallation()
    expect((panel.getByLabelText('alpha') as HTMLSelectElement).value).toBe('addon:sample/sample.out.alpha')
    expect((panel.getByLabelText('beta') as HTMLSelectElement).value).toBe('')
    await act(async () => { fireEvent.click(submit()) })
    expect(saved).toHaveLength(1)
    expect(saved[0]!.toml.match(/\[\[cables\]\]/g)).toHaveLength(2)
    expect(saved[0]!.toml).toContain('from = "domain:tasks.out.task_submitted"')
    expect(saved[0]!.toml).toContain('from = "addon:east/festival.out.alpha"')
    expect(saved[0]!.toml).not.toContain('addon:sample/sample')
    act(() => { resourceCache.clearAll() })
  })

  it('keeps every cable and group of a bound template, wherever its outputs lead', async () => {
    const cable = (id: string, fromJack: string, toJack: string, held: Partial<PatchbayCable> = {}): PatchbayCable =>
      ({ ...studio.patch.cables[0]!, id, fromJack, toJack, ...held })
    const template: PatchbayTemplate = {
      ...studio,
      templateId: 'preset-table-sample',
      groups: ['party', 'judges', 'gm', 'ops'].map(id => ({ ...studio.groups[0]!, id, name: id })),
      patch: {
        ...studio.patch,
        id: 'preset-table-sample',
        mounted: ['addon:table/table'],
        cables: [
          cable('scene', 'addon:table/table.out.scene', 'group:party.in.broadcast'),
          cable('scene-log', 'addon:table/table.out.scene', 'keeper:scribe.in.inbox'),
          cable('digest', 'addon:table/table.out.digest', 'group:party.in.broadcast',
            { wake: 'CARRY', gate: 'not(group_has_idle:judges)' }),
          // No output takes this place. The gate above still watches the judges, so only ops goes.
          cable('alarm', 'addon:table/table.out.alarm', 'group:ops.in.dispatch_one'),
          cable('alarm-judges', 'addon:table/table.out.alarm', 'group:judges.in.dispatch_one'),
          cable('close', 'group:party.out.all_idle', 'group:gm.in.dispatch_one'),
          cable('reread', 'group:gm.out.turn_closed', 'addon:table/table.in.refresh'),
        ],
      },
    }
    const { submit, selectInstallation, seatOutput, panel, transport, saved } = await mountBindingSheet(undefined,
      { presetId: 'preset-table-sample', templates: [template], outputs: ['scene', 'digest', 'weather'] })
    selectInstallation()
    expect(panel.getByText(/비어 있는 자리/).textContent).toContain('alarm')
    seatOutput('weather', 'addon:table/table.out.digest')
    await act(async () => { fireEvent.click(submit()) })
    const watched = { wake: 'carry', gate: 'not(group_has_idle:judges)' }
    expect(parseToml(saved[0]!.toml).cables).toMatchObject([
      { id: 'scene', from: 'addon:east/festival.out.scene', to: 'group:party.in.broadcast', wake: 'now' },
      { id: 'scene-log', from: 'addon:east/festival.out.scene', to: 'keeper:scribe.in.inbox', wake: 'now' },
      { id: 'digest', from: 'addon:east/festival.out.digest', to: 'group:party.in.broadcast', ...watched },
      { id: 'digest-1', from: 'addon:east/festival.out.weather', to: 'group:party.in.broadcast', ...watched },
      { id: 'close', from: 'group:party.out.all_idle', to: 'group:gm.in.dispatch_one', wake: 'now' },
      { id: 'reread', from: 'group:gm.out.turn_closed', to: 'addon:east/festival.in.refresh', wake: 'now' },
    ])
    expect(saved[0]!.toml).toContain('mounted = ["addon:east/festival"]')
    expect(vi.mocked(transport.saveGroup).mock.calls.map(([group]) => group.id)).toEqual(['party', 'judges', 'gm'])
    act(() => { resourceCache.clearAll() })
  })

  it('lays out the disabled preset copy under its actual new id and restores the original on overwrite', async () => {
    const starter = shippedPresetTemplates.find(t => t.templateId === 'preset-starter-handoff')!
    const saved: Array<{ id: string; toml: string }> = []
    const asked: typeof saved = []
    const transport: PatchbayTransport = {
      ...makeMockTransport(saved),
      viewDraft: async (id, toml) => {
        asked.push({ id, toml })
        return ok({ kind: 'validation_failure', reason: 'capture the submitted document' })
      },
    }
    await mountRack({ ...blankRackSnapshot(), patches: [starter.patch] }, { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-starter-handoff', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const fold = q('pb-preset-diagram') as HTMLDetailsElement
    await act(async () => {
      fold.open = true
      fireEvent(fold, new Event('toggle'))
    })
    expect(asked).toHaveLength(1)
    expect(asked[0]!.id).not.toBe(starter.patch.id)
    expect(asked[0]!.toml).toContain('enabled = false')
    await act(async () => { fireEvent.click(q('pb-preset-mode-overwrite')!) })
    expect(asked[1]?.id).toBe(starter.patch.id)
    await act(async () => { fireEvent.click(q('pb-preset-mode-new')!) })
    expect(asked[2]).toEqual(asked[0])
    await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    expect(saved).toEqual([asked[0]])
  })

  it('binds template groups only to selected, produced outputs of the running installation', async () => {
    const { submit, selectInstallation, seatOutput, panel, publish, inventory, transport, saved } = await mountBindingSheet()
    expect(submit().disabled).toBe(true)
    expect((q('patchbay-toggle-enabled') as HTMLButtonElement).disabled).toBe(true)
    selectInstallation()
    // Every output the installation rings, in Patchbay's order; only the one the template names starts connected.
    expect([...container.querySelectorAll('.pb-output-binding code')].map(code => code.textContent))
      .toEqual(['studio-check', 'studio-outdoors', 'studio-unknown', 'script_review'])
    expect(['studio-outdoors', 'studio-unknown', 'script_review']
      .map(id => (panel.getByLabelText(id) as HTMLSelectElement).value)).toEqual(['', '', ''])
    await act(async () => { fireEvent.click(q('pb-preset-step-studio-editors')!) })
    expect((q('pb-preset-seat-studio-editors-r-2') as HTMLInputElement).disabled).toBe(true)
    expect((panel.getByLabelText('studio-check') as HTMLSelectElement).value).toBe(STUDIO.editors)
    await toggleSeat(container, 'studio-editors', 'r-1')
    expect(q('pb-preset-sheet-skip')).toBeTruthy()
    seatOutput('studio-check', '')
    expect(submit().disabled).toBe(true)
    expect(q('pb-preset-sheet-skip')).toBeNull()
    seatOutput('studio-outdoors', STUDIO.panel)
    expect(submit().disabled).toBe(false)
    // A worker the server is retiring still reads `attached`.
    for (const gone of [{ stopping: true }, { runtime_presence: 'retained' as const }]) {
      await act(async () => { await publish({ ...inventory, instances: [{ ...inventory.instances[0]!, ...gone }] }) })
      expect(submit().disabled).toBe(true)
    }
    expect(transport.saveGroup).not.toHaveBeenCalled()
    await act(async () => { await publish({ ...inventory, instances: [{ ...inventory.instances[0]!, incarnation: 'second' }] }) })
    expect(submit().disabled).toBe(true)
    selectInstallation()
    seatOutput('studio-check', '')
    seatOutput('studio-outdoors', STUDIO.panel)
    await act(async () => { fireEvent.click(submit()) })
    expect(transport.saveGroup).toHaveBeenCalledTimes(1)
    expect(transport.saveGroup).toHaveBeenCalledWith(expect.objectContaining({ id: 'studio-panel', createOnly: true }))
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(saved).toHaveLength(1)
    expect(saved[0]!.toml).toContain('from = "addon:east/festival.out.studio-outdoors"')
    expect(saved[0]!.toml).toContain('to = "group:studio-panel.in.dispatch_one"')
    expect(saved[0]!.toml).toContain('enabled = false')
    expect(saved[0]!.toml).toContain('operator_authority = false')
    expect(saved[0]!.toml.match(/\[\[cables\]\]/g)).toHaveLength(1)
    act(() => { resourceCache.clearAll() })
  })

  it('keeps an editor assigned when a second installation output joins a different group', async () => {
    const { submit, selectInstallation, seatOutput, transport, saved } = await mountBindingSheet()
    selectInstallation()
    await toggleSeat(container, 'studio-editors', 'r-1')
    seatOutput('studio-outdoors', STUDIO.panel)
    await act(async () => { fireEvent.click(submit()) })
    expect(transport.saveGroup).toHaveBeenCalledTimes(2)
    expect(transport.setKeeperGroup).toHaveBeenCalledExactlyOnceWith('r-1', 'studio-editors')
    expect(saved).toHaveLength(1)
    act(() => { resourceCache.clearAll() })
  })

  it('forgets an assignment once the last output to its group is removed', async () => {
    const { submit, selectInstallation, seatOutput, transport } = await mountBindingSheet()
    selectInstallation()
    await toggleSeat(container, 'studio-editors', 'r-1')
    seatOutput('studio-outdoors', STUDIO.editors)
    seatOutput('studio-check', '')
    // The editors keep a step while one output still goes to them, and the Keeper keeps the seat.
    expect((q('pb-preset-seat-studio-editors-r-1') as HTMLInputElement).checked).toBe(true)
    seatOutput('studio-outdoors', STUDIO.panel)
    seatOutput('studio-check', STUDIO.editors)
    await act(async () => { fireEvent.click(submit()) })
    expect(transport.saveGroup).toHaveBeenCalledTimes(2)
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    act(() => { resourceCache.clearAll() })
  })

  it.each(['group', 'assignment'])('stops a bound apply if the worker changes during the %s write', async step => {
    const { submit, selectInstallation, publish, inventory, transport } = await mountBindingSheet()
    selectInstallation()
    await toggleSeat(container, 'studio-editors', 'r-1')
    const replace = () => publish({ ...inventory, instances: [{ ...inventory.instances[0]!, incarnation: 'replacement' }] })
    if (step === 'group') {
      vi.mocked(transport.saveGroup).mockImplementationOnce(async input => {
        await replace()
        return ok({ kind: 'saved', group: { ...input, members: [], outJacks: [], checks: [], checkRuns: null, requiredIdentities: [] } })
      })
    } else {
      vi.mocked(transport.setKeeperGroup!).mockImplementationOnce(async (keeperName, groupId) => {
        await replace()
        return ok({ kind: 'updated', keeperName, groupId })
      })
    }
    await act(async () => { fireEvent.click(submit()) })
    expect(transport.saveGroup).toHaveBeenCalledTimes(1)
    expect(transport.setKeeperGroup).toHaveBeenCalledTimes(step === 'group' ? 0 : 1)
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(q('pb-preset-sheet-error')?.textContent).toContain(step === 'group' ? '그룹 생성 1개' : 'Keeper 배정 1명')
    act(() => { resourceCache.clearAll() })
  })

  it('stops applying a preset when someone else just created its group', async () => {
    const transport = makeMockTransport([])
    vi.mocked(transport.saveGroup).mockResolvedValueOnce(ok({
      kind: 'validation_failure', reason: 'Group already exists',
    }))
    await mountRack(makeFixtureSnapshot(), { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply', 'pb-preset-sheet-submit']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    expect(transport.saveGroup).toHaveBeenCalledTimes(1)
    expect(transport.saveGroup).toHaveBeenCalledWith(expect.objectContaining({ createOnly: true }))
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(q('pb-preset-sheet-error')?.textContent).toContain('Group already exists')
  })
})
