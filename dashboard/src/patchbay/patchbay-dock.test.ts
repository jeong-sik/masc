// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetAuthStateForTests } from '../core/auth'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'
import { resourceCache } from '../core/resource-cache'
import {
  decodeDockOutcome,
  decodeDockTargetsOutcome,
  dockAnswerInput,
  dockSubjectInput,
  dockTargetInput,
  type DockAnswer,
  type DockSubject,
  type DockTarget,
} from './patchbay-dock'
import { defaultPatchbayTransport } from './patchbay-relay'
import type { PatchResponse } from './patchbay-model.test-fixture'

type DockPayload = Parameters<typeof decodeDockOutcome>[0]
type TargetsPayload = Parameters<typeof decodeDockTargetsOutcome>[0]

/** Stands in for the rack's reading of a patch: these tests are not about it. */
const noPatch = () => {
  throw new Error('no patch is read in this test')
}

describe('dock inputs', () => {
  it('sets the one field of the kind that is dragged', () => {
    const subjects: readonly DockSubject[] = [
      { kind: 'module', address: 'keeper:scout' },
      { kind: 'template', template: 'UTILITY_GATE' },
      { kind: 'cable_from_jack', outJack: 'keeper:scout.out.turn_closed' },
      { kind: 'cable_from_card', address: 'group:builders' },
    ]
    expect(subjects.map(dockSubjectInput)).toEqual([
      { module: 'keeper:scout' },
      { template: 'UTILITY_GATE' },
      { cableFromJack: 'keeper:scout.out.turn_closed' },
      { cableFromCard: 'group:builders' },
    ])
  })

  it('sets the one field of the place it is dropped on', () => {
    const targets: readonly DockTarget[] = [
      { kind: 'bay_gap', insertIndex: 0 },
      { kind: 'bay_slot', bayIndex: 1, slotIndex: 2 },
      { kind: 'cable_splice', cableId: 'c-1' },
      { kind: 'in_jack', inJack: 'keeper:reader.in.inbox' },
      { kind: 'in_card', address: 'keeper:reader' },
    ]
    expect(targets.map(dockTargetInput)).toEqual([
      { bayGap: 0 },
      { baySlot: { bayIndex: 1, slotIndex: 2 } },
      { cableSplice: 'c-1' },
      { inJack: 'keeper:reader.in.inbox' },
      { inCard: 'keeper:reader' },
    ])
  })

  it('sets the one value of an answer, and keeps a false flag and a zero', () => {
    const answers: readonly DockAnswer[] = [
      { kind: 'text', fieldId: 'name', text: 'scout' },
      { kind: 'number', fieldId: 'quorum', number: 0 },
      { kind: 'flag', fieldId: 'exclude_actor', flag: false },
      { kind: 'items', fieldId: 'branches', items: ['a', 'b'] },
    ]
    expect(answers.map(dockAnswerInput)).toEqual([
      { fieldId: 'name', text: 'scout' },
      { fieldId: 'quorum', number: 0 },
      { fieldId: 'exclude_actor', flag: false },
      { fieldId: 'branches', items: ['a', 'b'] },
    ])
  })
})

describe('decodeDockOutcome', () => {
  it('reads every question kind, in the order asked', () => {
    const payload: DockPayload = {
      __typename: 'PatchbayDockNeedsAnswers',
      questions: [
        { __typename: 'PatchbayDockTextQuestion', fieldId: 'name', prompt: '이름', required: true, placeholder: 'scout', suggestions: ['scout'], slug: false },
        { __typename: 'PatchbayDockSelectQuestion', fieldId: 'in_port', prompt: '받음 잭 선택', required: true, options: [{ key: 'dispatch_one', label: '구성원 1명' }], defaultKey: null },
        { __typename: 'PatchbayDockNumberQuestion', fieldId: 'quorum', prompt: '인원', required: true, minNumber: 1, defaultNumber: 2 },
        { __typename: 'PatchbayDockListQuestion', fieldId: 'branches', prompt: '분기 이름', required: true, minItems: 2, defaultItems: ['a', 'b'] },
        { __typename: 'PatchbayDockFlagQuestion', fieldId: 'exclude_actor', prompt: '보낸 쪽 제외', required: false, defaultFlag: true },
        { __typename: 'PatchbayDockAuthorityQuestion', fieldId: 'operator_authority', prompt: '운영자 보호', required: true, detail: 'in.act' },
      ],
      rejected: null,
    }
    const outcome = decodeDockOutcome(payload, noPatch)
    expect(outcome.ok).toBe(true)
    if (!outcome.ok || outcome.value.kind !== 'needs_answers') return
    expect(outcome.value.rejected).toBeNull()
    expect(outcome.value.questions.map((q) => [q.kind, q.fieldId, q.required])).toEqual([
      ['text', 'name', true],
      ['select', 'in_port', true],
      ['number', 'quorum', true],
      ['list', 'branches', true],
      ['flag', 'exclude_actor', false],
      ['authority', 'operator_authority', true],
    ])
    expect(outcome.value.questions[1]).toMatchObject({ options: [{ key: 'dispatch_one', label: '구성원 1명' }], defaultKey: null })
    expect(outcome.value.questions[2]).toMatchObject({ minNumber: 1, defaultNumber: 2 })
    expect(outcome.value.questions[4]).toMatchObject({ defaultFlag: true })
  })

  it('says which answer was not enough, or that the answers name a drop the patch does not take', () => {
    const missing = decodeDockOutcome(
      { __typename: 'PatchbayDockNeedsAnswers', questions: [], rejected: { fieldId: 'name', refusal: null, detail: 'missing answer: name' } },
      noPatch,
    )
    expect(missing).toEqual({
      ok: true,
      value: { kind: 'needs_answers', questions: [], rejected: { fieldId: 'name', refusal: null, detail: 'missing answer: name' } },
    })
    const refusedByAnswers = decodeDockOutcome(
      { __typename: 'PatchbayDockNeedsAnswers', questions: [], rejected: { fieldId: null, refusal: 'TURNLESS_CYCLE', detail: 'cycle' } },
      noPatch,
    )
    expect(refusedByAnswers).toEqual({
      ok: true,
      value: { kind: 'needs_answers', questions: [], rejected: { fieldId: null, refusal: 'TURNLESS_CYCLE', detail: 'cycle' } },
    })
  })

  it('reads a refusal, a draft that is not a patch, and the patch of a docked drop', () => {
    expect(decodeDockOutcome({ __typename: 'PatchbayDockRefused', code: 'OUTPUT_ONLY_TARGET', detail: 'tool is output-only' }, noPatch)).toEqual({
      ok: true,
      value: { kind: 'refused', code: 'OUTPUT_ONLY_TARGET', detail: 'tool is output-only' },
    })
    expect(decodeDockOutcome({ __typename: 'PatchValidationFailure', reason: 'missing [patch]' }, noPatch)).toEqual({
      ok: true,
      value: { kind: 'invalid_draft', reason: 'missing [patch]' },
    })
    const readPatch = vi.fn(() => ({
      id: 'draft', name: 'draft', description: '', enabled: true, operatorAuthority: false, toml: '', utilities: [], walks: [], cables: [],
    }))
    const patchRef = { ' $fragmentSpreads': {} } as Extract<DockPayload, { readonly __typename: 'PatchbayDocked' }>['patch']
    const docked = decodeDockOutcome({ __typename: 'PatchbayDocked', patch: patchRef, focusModule: null }, readPatch)
    expect(readPatch).toHaveBeenCalledWith(patchRef)
    expect(docked.ok && docked.value.kind === 'docked' ? [docked.value.patch.id, docked.value.focusModule] : null).toEqual(['draft', null])
  })

  it('does not read a value it does not know as something else', () => {
    const futureResult = { __typename: '%other' } as DockPayload
    expect(decodeDockOutcome(futureResult, noPatch).ok).toBe(false)
    const futureCode = { __typename: 'PatchbayDockRefused', code: 'FUTURE_CODE', detail: '' } as unknown as DockPayload
    expect(decodeDockOutcome(futureCode, noPatch)).toEqual({ ok: false, error: 'Unknown PatchbayDockRefusalCode: FUTURE_CODE' })
    const futureQuestion = {
      __typename: 'PatchbayDockNeedsAnswers',
      questions: [{ __typename: '%other' }],
      rejected: null,
    } as DockPayload
    expect(decodeDockOutcome(futureQuestion, noPatch).ok).toBe(false)
    const futureRejection = {
      __typename: 'PatchbayDockNeedsAnswers',
      questions: [],
      rejected: { fieldId: null, refusal: 'FUTURE_CODE', detail: '' },
    } as unknown as DockPayload
    expect(decodeDockOutcome(futureRejection, noPatch).ok).toBe(false)
  })
})

describe('decodeDockTargetsOutcome', () => {
  it('keeps one check for each target, in the order sent', () => {
    const payload: TargetsPayload = {
      __typename: 'PatchbayDockTargets',
      checks: [
        { refusal: null, detail: null },
        { refusal: 'DUPLICATE_CABLE', detail: 'already wired' },
        { refusal: null, detail: null },
      ],
    }
    expect(decodeDockTargetsOutcome(payload)).toEqual({
      ok: true,
      value: {
        kind: 'checked',
        checks: [{ takes: true }, { takes: false, code: 'DUPLICATE_CABLE', detail: 'already wired' }, { takes: true }],
      },
    })
  })

  it('reads a draft that is not a patch, and refuses a value it does not know', () => {
    expect(decodeDockTargetsOutcome({ __typename: 'PatchValidationFailure', reason: 'missing [patch]' })).toEqual({
      ok: true,
      value: { kind: 'invalid_draft', reason: 'missing [patch]' },
    })
    expect(decodeDockTargetsOutcome({ __typename: '%other' } as TargetsPayload).ok).toBe(false)
    const futureCode = {
      __typename: 'PatchbayDockTargets',
      checks: [{ refusal: 'FUTURE_CODE', detail: '' }],
    } as unknown as TargetsPayload
    expect(decodeDockTargetsOutcome(futureCode).ok).toBe(false)
  })
})

describe('defaultPatchbayTransport dock queries', () => {
  beforeEach(() => {
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
    resourceCache.clearAll()
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  /** The variables of each request, whether it went as GET or as POST. */
  function answerWith(...replies: readonly unknown[]): unknown[] {
    const sent: unknown[] = []
    let next = 0
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (typeof init?.body === 'string') {
        const body: unknown = JSON.parse(init.body)
        if (typeof body === 'object' && body !== null && 'variables' in body) sent.push(body.variables)
      } else {
        const raw = new URL(url, 'http://localhost').searchParams.get('variables')
        sent.push(raw === null ? null : JSON.parse(raw))
      }
      const reply = replies[Math.min(next, replies.length - 1)]
      next += 1
      return new Response(JSON.stringify({ data: reply }), { status: 200, headers: { 'content-type': 'application/json' } })
    })
    return sent
  }

  const draft = { id: 'draft', toml: '[patch]\nname = "Draft"\n' }

  it('sends one drop to Query.patchbayDock and reads the document after it', async () => {
    const sent = answerWith({
      patchbayDock: {
        __typename: 'PatchbayDocked',
        focusModule: 'keeper:reader',
        patch: {
          id: 'draft',
          revision: 'after-drop',
          name: 'Draft',
          description: '',
          enabled: true,
          authority: { __typename: 'PatchbaySharedPatch', editable: true, deletable: true },
          archetype: null,
          cover: null,
          mounted: [],
          bays: [],
          layout: {
            bays: [
              { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'keeper:scout', kind: 'KEEPER', slotIndex: 0 }] },
              { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'keeper:reader', kind: 'KEEPER', slotIndex: 0 }] },
            ],
            cables: [{ cableId: 'c-1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
          },
          toml: '[patch]\nname = "Draft"\n',
          utilities: [],
          outsideText: [],
          judges: [],
          walks: [],
          selfRunningLoop: null,
          cables: [
            {
              id: 'c-1',
              fromJack: 'keeper:scout.out.turn_closed',
              toJack: 'keeper:reader.in.inbox',
              wake: 'NOW',
              whenFilter: 'any',
              excludeActor: false,
              gate: null,
              fromJackProduced: true,
              review: null,
              judge: null,
              members: null,
              passage: null,
              lastSubjectKey: null,
              lastFiredAt: null,
            },
          ],
        } satisfies PatchResponse,
      },
    })

    const res = await defaultPatchbayTransport.dock!(
      draft,
      { kind: 'cable_from_card', address: 'keeper:scout' },
      { kind: 'in_card', address: 'keeper:reader' },
      [{ kind: 'flag', fieldId: 'exclude_actor', flag: false }],
      new AbortController().signal,
    )
    expect(sent).toEqual([
      {
        patchId: 'draft',
        toml: draft.toml,
        subject: { cableFromCard: 'keeper:scout' },
        target: { inCard: 'keeper:reader' },
        answers: [{ fieldId: 'exclude_actor', flag: false }],
      },
    ])
    if (!res.ok || res.value.kind !== 'docked') throw new Error('Expected a connected patch after the drop')
    expect(res.value.focusModule).toBe('keeper:reader')
    expect(res.value.patch.revision).toBe('after-drop')
    expect(res.value.patch.outsideText).toEqual([])
    expect(res.value.patch.cables.map((c) => [c.fromJack, c.toJack])).toEqual([
      ['keeper:scout.out.turn_closed', 'keeper:reader.in.inbox'],
    ])
    expect(res.value.patch.layout?.cables[0]?.geometry).toBe('FORWARD')
  })

  it('fails closed on an answer it does not know', async () => {
    answerWith({ patchbayDock: { __typename: 'PatchbayDockRefused', code: 'FUTURE_CODE', detail: '' } })
    const res = await defaultPatchbayTransport.dock!(
      draft,
      { kind: 'module', address: 'keeper:scout' },
      { kind: 'bay_gap', insertIndex: 0 },
      [],
      new AbortController().signal,
    )
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error.kind).toBe('decode')
    expect(res.error.message).toContain('FUTURE_CODE')
  })

  it('asks Query.patchbayDockTargets about every place at once', async () => {
    const sent = answerWith({
      patchbayDockTargets: {
        __typename: 'PatchbayDockTargets',
        checks: [
          { refusal: null, detail: null },
          { refusal: 'OPERATOR_AUTHORITY_REQUIRED', detail: 'in.act needs an admin' },
        ],
      },
    })
    const res = await defaultPatchbayTransport.dockTargets!(
      draft,
      { kind: 'cable_from_jack', outJack: 'domain:tasks.out.task_submitted' },
      [
        { kind: 'in_jack', inJack: 'keeper:reader.in.inbox' },
        { kind: 'in_jack', inJack: 'addon:run1/judge.in.act:judge' },
      ],
      new AbortController().signal,
    )
    expect(sent).toEqual([
      {
        patchId: 'draft',
        toml: draft.toml,
        subject: { cableFromJack: 'domain:tasks.out.task_submitted' },
        targets: [{ inJack: 'keeper:reader.in.inbox' }, { inJack: 'addon:run1/judge.in.act:judge' }],
      },
    ])
    expect(res).toEqual({
      ok: true,
      value: {
        kind: 'checked',
        checks: [{ takes: true }, { takes: false, code: 'OPERATOR_AUTHORITY_REQUIRED', detail: 'in.act needs an admin' }],
      },
    })
  })
})
