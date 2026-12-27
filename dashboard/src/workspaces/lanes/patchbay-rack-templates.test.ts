import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { shellToasts } from '../../shell/shell-state'
import type { PatchbayGroupCheck, PatchbaySnapshot, PatchbayTemplate } from '../../patchbay/patchbay-model'
import { PatchbayRack } from './patchbay-rack'
import { findPatchbayPreset, shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { refusedReasonLabel } from '../../lib/patchbay-refused-reason'
import {
  blankRackSnapshot,
  cableCount,
  container,
  jackEl,
  makeAndReview,
  makeMockTransport,
  mountListening,
  mountRack,
  openPresetMenu,
  patchbayChanged,
  q,
  setUpRack,
  storedWithCable,
  templateItem,
  toggleSeat,
} from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('templates and presets on the rack', () => {
  setUpRack()

  it('previews domain workflow presets with Korean titles, duty subtitles, no invented members, server cables, PULSE, and exits cleanly via 닫기 / Escape', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    const snap = makeFixtureSnapshot()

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

    // Open `프리셋 ▾` popover and stage 출판·교열 (publishing house: 4 Korean groups, 5 cables).
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(5)
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-deck"]')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-publishing-house"]') as HTMLButtonElement)
    })

    expect(container.querySelector('[data-testid="pb-mod-group-writers-desk"]')?.textContent).toContain('집필 데스크')
    expect(container.querySelector('[data-testid="pb-mod-group-copy-edit"]')?.textContent).toContain('교열·교정 그룹')
    expect(container.querySelector('[data-testid="pb-mod-group-art-layout"]')?.textContent).toContain('조판·디자인')
    expect(container.querySelector('[data-testid="pb-mod-group-chief-press"]')?.textContent).toContain('편집장')

    const roles = [...container.querySelectorAll('.pb-role-sub')].map((el) => el.textContent?.trim())
    expect(roles).toEqual(expect.arrayContaining(['원고 집필·개정', '팩트체크·교정', '표지·본문 조판', '인쇄 승인']))
    // The server has none of these groups, so the preview draws them empty: no member chip, no 예시 tag, and
    // no 그룹 삭제 button for a group that is not stored.
    expect(container.querySelector('[data-testid="pb-mod-group-writers-desk"]')?.textContent).toContain('배정된 Keeper 없음')
    expect(container.querySelectorAll('.pb-tpl-note')).toHaveLength(0)
    expect(container.querySelectorAll('[data-testid^="pb-mod-group-"] .pb-member')).toHaveLength(0)
    expect(container.querySelectorAll('button[title="그룹 삭제"]')).toHaveLength(0)
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(5)
    expect(container.querySelectorAll('button button')).toHaveLength(0)

    // Shift+click PULSE fires cascading signal waves on staged preset cables.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-group:writers-desk.out.task_submitted"]') as HTMLButtonElement, { shiftKey: true })
    })
    expect(container.querySelector('[data-testid="patchbay-cable-draft-to-proof"]')?.getAttribute('data-pulsing')).toBe('true')
    expect(container.querySelector('[data-testid="patchbay-cable-draft-to-layout"]')?.getAttribute('data-pulsing')).toBe('true')

    // 닫기 restores previous patch non-destructively without persisting.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-exit"]') as HTMLButtonElement)
    })
    expect(savedCalls).toHaveLength(0)
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(5)
    expect(container.querySelector('[data-testid="pb-mod-group-builders"]')).not.toBeNull()

    // Stage 음악 제작 via popover and dismiss via Escape key.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-music-studio"]') as HTMLButtonElement)
    })
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(6)
    expect(container.querySelector('[data-testid="pb-mod-group-stem-synths"]')?.textContent).toContain('작곡·신스')

    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))
    })
    expect(container.querySelector('[data-testid="pb-mod-group-builders"]')).not.toBeNull()
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(5)
  })

  it('opens 1-step preset Keeper role sheet, runs saveGroup -> setKeeperGroup -> savePatch sequentially, preserves errors, and skips admin steps for writers', async () => {
    const adminSaved: Array<{ id: string; toml: string }> = []
    const assignedCalls: Array<{ keeperName: string; groupId: string | null }> = []
    const callOrder: string[] = []
    const baseTransport = makeMockTransport(adminSaved, assignedCalls)
    const adminTransport: PatchbayTransport = {
      ...baseTransport,
      saveGroup: vi.fn(async (input) => {
        callOrder.push(`saveGroup:${input.id}`)
        return baseTransport.saveGroup(input)
      }),
      setKeeperGroup: vi.fn(async (keeperName, groupId) => {
        callOrder.push(`setKeeperGroup:${keeperName}->${groupId}`)
        return baseTransport.setKeeperGroup!(keeperName, groupId)
      }),
      savePatch: vi.fn(async (id, toml, createOnly) => {
        callOrder.push(`savePatch:${id}`)
        return baseTransport.savePatch(id, toml, createOnly)
      }),
    }
    const base = makeFixtureSnapshot()
    const snapWithExisting: PatchbaySnapshot = {
      ...base,
      configuredKeeperNames: ['real-dev-1', 'k-jiwon', 'k-taeho'],
      groups: [
        ...base.groups,
        {
          id: 'app-builders',
          name: 'App Builders Live',
          description: 'BUILD',
          instructions: 'live',
          goals: ['g-alpha'],
          members: [{ name: 'real-dev-1', status: 'IDLE' }],
          requiredIdentities: [],
          outJacks: [],
          checks: [],
          checkRuns: null,
        },
      ],
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snapWithExisting,
          transport: adminTransport,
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
    // Live member on existing group is preserved (not marked 예시).
    const existingGroupCard = container.querySelector('[data-testid="pb-mod-group-app-builders"]')!
    expect(existingGroupCard.textContent).toContain('real-dev-1')
    expect(existingGroupCard.querySelectorAll('.pb-tpl-note')).toHaveLength(0)

    // Clicking `이 프리셋 적용` opens the 1-step Keeper role assignment sheet.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-sheet"]')).not.toBeNull()

    // The destination is an existing, renamed group, not the preset's default name.
    const existing = container.querySelector('[data-testid="pb-preset-step-app-builders"]')!
    expect(existing.textContent).toContain('App Builders Live')
    expect(existing.textContent).toContain('app-builders')
    expect(container.querySelector('.pb-sheet-groups')!.textContent).toContain('App Builders Live')
    // The group the workspace has is used as it is, and the sheet says so.
    const notes = [...container.querySelectorAll('.pb-sheet-groups li')].map((row) =>
      [...row.querySelectorAll('.pb-tpl-note')].map((note) => note.textContent).join(' '))
    expect(notes).toEqual(['기존 그룹 사용', '신규', '신규'])
    const duties = [...container.querySelectorAll('.pb-sheet-groups .pb-sheet-role-desc')].map((duty) => duty.textContent)
    const carried = findPatchbayPreset('preset-it-studio')!.groups
    expect(duties).toEqual(['BUILD', carried[1]!.description, carried[2]!.description])
    // The first step is the stored group: its member stays, so the box is checked and fixed.
    const member = container.querySelector<HTMLInputElement>('[data-testid="pb-preset-seat-app-builders-real-dev-1"]')!
    expect(member.checked).toBe(true)
    expect(member.disabled).toBe(true)
    expect(member.closest('label')!.textContent).toContain('지금 구성원')

    // Assign `k-jiwon` to `code-review` and `k-taeho` to `sre-release`.
    await toggleSeat(container, 'code-review', 'k-jiwon')
    await toggleSeat(container, 'sre-release', 'k-taeho')
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })

    await waitFor(() => {
      expect(adminSaved).toHaveLength(1)
    })
    expect(adminTransport.saveGroup).toHaveBeenCalledTimes(2)
    // A new group is written with what the template's group file holds.
    for (const id of ['code-review', 'sre-release']) {
      const carried = findPatchbayPreset('preset-it-studio')!.groups.find((group) => group.id === id)!
      expect(carried.instructions).not.toBe('')
      expect(adminTransport.saveGroup).toHaveBeenCalledWith({
        id,
        createOnly: true,
        name: carried.name,
        description: carried.description,
        instructions: carried.instructions,
        goals: carried.goals,
        requiredIdentities: carried.requiredIdentities,
        checks: carried.checks,
      })
    }
    expect(assignedCalls).toEqual([
      { keeperName: 'k-jiwon', groupId: 'code-review' },
      { keeperName: 'k-taeho', groupId: 'sre-release' },
    ])
    expect(callOrder).toEqual([
      'saveGroup:code-review',
      'saveGroup:sre-release',
      'setKeeperGroup:k-jiwon->code-review',
      'setKeeperGroup:k-taeho->sre-release',
      'savePatch:preset-it-studio',
    ])
    expect(adminSaved[0]!.id).toBe('preset-it-studio')
    expect(adminSaved[0]!.toml).toContain('operator_authority = false')

    // Re-previewing an already-applied preset must never emit duplicate <option value> entries.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    const select = container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement
    const optionValues = [...select.options].map((o) => o.value)
    expect(new Set(optionValues).size).toBe(optionValues.length)

    // Non-admin writer skips saveGroup & setKeeperGroup and persists patch directly after confirming sheet.
    const writerSaved: Array<{ id: string; toml: string }> = []
    const writerTransport = makeMockTransport(writerSaved)
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: false,
          canWrite: true,
          initialSnapshot: makeFixtureSnapshot(),
          transport: writerTransport,
        }),
        { container },
      )
    })

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-music-studio"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(writerSaved).toHaveLength(1)
    })
    expect(writerTransport.saveGroup).not.toHaveBeenCalled()
    expect(writerTransport.setKeeperGroup).not.toHaveBeenCalled()
    expect(writerSaved[0]!.id).toBe('preset-music-studio')
  })

  it('creates a template group with the checks its file defines and leaves the runner and the harness to the operator', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const base = makeMockTransport(saved, [])
    const saveGroup = vi.fn(base.saveGroup)
    const shipped: PatchbayGroupCheck = {
      name: 'page',
      runner: null,
      harnessSha256: null,
      timeoutSec: 600,
      argv: ['sh', '-c', 'sh harness/check.sh deliverable.tar'],
      steps: ['schema', 'render'],
    }
    const snapshot = makeFixtureSnapshot()
    const templates = snapshot.templates.map((template) => template.templateId !== 'preset-it-studio'
      ? template
      : {
          ...template,
          groups: template.groups.map((group) => (group.id === 'code-review' ? { ...group, checks: [shipped] } : group)),
        })
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: { ...snapshot, templates, configuredKeeperNames: ['k-jiwon'] },
          transport: { ...base, saveGroup },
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
    await toggleSeat(container, 'code-review', 'k-jiwon')
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(saved).toHaveLength(1)
    })
    const sent = new Map(saveGroup.mock.calls.map(([input]) => [input.id, input.checks]))
    expect(sent.get('code-review')).toEqual([shipped])
    expect(sent.get('sre-release')).toEqual([])
  })

  const selectedPatch = () =>
    (container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement).value

  it('lists the server\'s templates in the preset menu and opens one as an unsaved patch that is off', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...blankRackSnapshot(), templates: [makeAndReview()] }, { savedCalls })
    await openPresetMenu()
    const item = templateItem('make-and-review')!
    expect(item.textContent).toContain('만들고 검수하기')
    expect(item.textContent).toContain('1선')
    expect(item.textContent).toContain('조정자 Keeper 자리')
    expect(item.disabled).toBe(false)
    // The template names no cover, so its row draws a poster and no picture is picked for it.
    expect(item.querySelector('.lh-tile')?.getAttribute('data-has-cover')).toBe('false')
    expect(item.querySelector('svg.lh-poster-svg')).not.toBeNull()
    expect(item.querySelector('.pb-pop-badge[data-archetype="pipeline"]')).not.toBeNull()

    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await act(async () => {
      fireEvent.click(item)
    })
    expect(container.querySelector('[data-testid="pb-preset-deck"]')).toBeNull()
    expect(selectedPatch()).toBe('make-and-review')
    expect(container.querySelector('[data-testid="patchbay-toggle-enabled"]')?.getAttribute('data-active')).toBe('false')
    expect(shellToasts.peek().filter((t) => t.id > toastMark).map((t) => t.message).join(' ')).toContain('꺼진 초안 make-and-review')

    const saveBtn = container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement
    expect(saveBtn.disabled).toBe(false)
    await act(async () => {
      fireEvent.click(saveBtn)
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('make-and-review')
    expect(savedCalls[0]!.toml).toContain('enabled = false')
    expect(savedCalls[0]!.toml).toContain('from = "group:workers.out.verdict_approved"')
    expect(savedCalls[0]!.toml).toContain('to = "keeper:coordinator.in.inbox"')
  })

  it.each([null, 'poster-a78'])('draws one poster for a template in the menu and on the rack (cover %s)', async (cover) => {
    const base = blankRackSnapshot()
    const template = makeAndReview()
    const patch = { ...template.patch, cover }
    const music = { ...base.groups[0]!, id: 'workers', name: '음악 녹음 스튜디오', description: 'music mix mastering song album' }
    await mountRack({
      ...base,
      groups: [music],
      patches: [{ ...base.patches[0]!, id: template.templateId, name: 'mine' }],
      templates: [{ ...template, patch }],
    })
    // The gradient ids are React's own, one per tile, so they are left out of the comparison.
    const poster = (tile: Element | null | undefined) =>
      tile?.querySelector('svg.lh-poster-svg')?.outerHTML.replace(/(id="|url\(#)[^")]+/g, '$1')
    await openPresetMenu()
    const item = templateItem(template.templateId)!
    const listed = poster(item.querySelector('.lh-tile'))
    await act(async () => { fireEvent.click(item) })
    expect(selectedPatch()).toBe('make-and-review-1')
    expect(listed).toBeTruthy()
    expect(poster(container.querySelector('.lh-tile--pb-flagship'))).toBe(listed)
  })

  it('opens a template under a free id when a patch already has the template\'s id', async () => {
    const base = blankRackSnapshot()
    await mountRack({
      ...base,
      patches: [{ ...base.patches[0]!, id: 'make-and-review', name: 'mine' }],
      refusedPatches: [{ idOrFile: 'make-and-review-1', reason: 'invalid_toml', detail: null }],
      templates: [makeAndReview()],
    })
    await openPresetMenu()
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    expect(selectedPatch()).toBe('make-and-review-2')
  })

  it('shows templates to a reader who cannot write, and opens none', async () => {
    await mountRack({ ...blankRackSnapshot(), templates: [makeAndReview()] }, { canWrite: false })
    await openPresetMenu()
    expect(templateItem('make-and-review')!.disabled).toBe(true)
    expect(templateItem('make-and-review')!.title).toContain('쓰기 권한')
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    expect(container.querySelector('[data-testid="pb-preset-deck"]')).not.toBeNull()
    expect(selectedPatch()).toBe('blank-rack')
  })

  it('shows an unreadable approval policy before the file error even with no editable patch', async () => {
    await mountRack({
      ...blankRackSnapshot(), patches: [],
      outsideTextPolicy: { readable: false, problems: [], writers: [], effects: [] },
      refusedPatches: [{ idOrFile: 'bad.toml', reason: 'invalid_toml', detail: 'line 2' }],
    }, { canWrite: false })
    const faults = container.querySelector('[data-testid="pb-mod-faults"]')!
    expect(faults.textContent).toContain('2건')
    expect(faults.querySelector('.pb-fault-list')?.firstElementChild?.textContent).toContain('승인 규칙을 모두 읽지 못했습니다')
  })

  it('keeps runtime problems visible after the original patch was saved', async () => {
    const problem = 'desk의 내장 도구는 승인 없이 외부에서 작업할 수 있습니다.'
    await mountRack({
      ...blankRackSnapshot(),
      outsideTextPolicy: { readable: true, problems: [problem], writers: [], effects: [] },
    })
    expect(container.querySelector('[data-testid="pb-fault-approval"]')?.textContent).toContain(problem)
  })

  it('has no template section when the server ships none, and names a template file it could not read', async () => {
    await mountRack({
      ...blankRackSnapshot(),
      templates: [],
      refusedTemplates: [{ idOrFile: 'broken.toml', reason: 'invalid_toml', detail: 'line 3' }],
    })
    await openPresetMenu()
    expect(container.querySelector('[data-testid="pb-template-list"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-fault-template-broken.toml"]')?.textContent).toContain('템플릿 broken.toml')
    expect(container.querySelector('[data-testid="pb-mod-faults"]')?.textContent).toContain('1건')
  })

  it('says in words why a patch file was set aside, with the server\'s sentence under it', async () => {
    const detail = "walk:imp-guest of patch 'imp-guests' reads the memory digest and holds a tool that sends text outside masc"
    await mountRack({
      ...blankRackSnapshot(),
      refusedPatches: [
        { idOrFile: 'imp-guests.toml', reason: 'walk_law', detail },
        { idOrFile: 'later.toml', reason: 'a_code_added_later', detail: null },
      ],
    })
    const refused = container.querySelector<HTMLElement>('[data-testid="pb-fault-patch-imp-guests.toml"]')!
    expect(refused.textContent).toContain(`imp-guests.toml · ${refusedReasonLabel('walk_law')}`)
    expect(refused.querySelector('.pb-fault-detail')?.textContent).toBe(detail)
    expect(refused.title).toBe('walk_law')
    // A code this screen does not know is shown as the server sent it.
    const later = container.querySelector<HTMLElement>('[data-testid="pb-fault-patch-later.toml"]')!
    expect(later.textContent?.trim()).toBe('later.toml · a_code_added_later')
  })

  it('never substitutes local preset wiring for an empty or refused server catalog', async () => {
    await mountRack({ ...blankRackSnapshot(), templates: [], refusedTemplates: [
      { idOrFile: 'preset-starter-handoff', reason: 'invalid_graph', detail: 'source jack refused' },
    ] })
    await openPresetMenu()
    expect(container.querySelector('[data-testid="pb-presets-empty"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-preset-preset-starter-handoff"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-preset-deck"]')?.textContent).toContain('source jack refused')
  })

  it('previews and applies the server document with the existing preset role workflow', async () => {
    const original = shippedPresetTemplates.find((template) => template.templateId === 'preset-starter-handoff')!
    const template: PatchbayTemplate = { ...original, patch: { ...original.patch, cables: [{
      ...original.patch.cables[0]!, id: 'server-new-wiring', fromJack: 'domain:tasks.out.task_created',
    }] } }
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    await mountRack({ ...blankRackSnapshot(), templates: [template] }, { transport })
    await openPresetMenu()
    expect(templateItem(template.templateId)).toBeNull() // one catalog card, not a second plain-template card
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-starter-handoff"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-sheet"]')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    expect(savedCalls).toHaveLength(1)
    expect(savedCalls[0]!.toml).toContain('id = "server-new-wiring"')
    expect(savedCalls[0]!.toml).toContain('from = "domain:tasks.out.task_created"')
    expect(savedCalls[0]!.toml).toContain('enabled = false')
    expect(savedCalls[0]!.toml).not.toContain('reject-to-builder')
  })

  it('draws the group of the open preset draft when a new template names a different group', async () => {
    const base = storedWithCable()
    const seed = base.patches[0]!
    const templateId = 'preset-it-studio'
    const snapshot = (toJack: string) => ({
      ...base,
      templates: [{
        templateId,
        patch: { ...seed, id: templateId, cables: [{ ...seed.cables[0]!, toJack }] },
        groups: [],
        card: findPatchbayPreset(templateId)!,
      }],
    })
    const before = 'group:triage.in.dispatch_one'
    const after = 'group:escalation.in.dispatch_one'
    const { send, synced } = await mountListening(snapshot(before), { current: snapshot(after) })
    await act(async () => { fireEvent.click(q('pb-preset-menu-btn')!) })
    await act(async () => { fireEvent.click(q(`pb-preset-${templateId}`)!) })
    expect(jackEl(before)).not.toBeNull()
    synced.mockClear()
    await send(patchbayChanged())
    await waitFor(() => expect(synced).toHaveBeenCalled())
    expect(jackEl(before)).not.toBeNull()
    expect(jackEl(after)).toBeNull()
    expect(cableCount()).toBe(1)
  })
})
