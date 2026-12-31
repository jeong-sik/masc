import { parse as parseToml } from 'smol-toml'
import { describe, expect, it, onTestFinished, vi } from 'vitest'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { shellToasts } from '../../shell/shell-state'
import { renderPatchToml, type PatchbayPatch, type PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { PatchbayRack } from './patchbay-rack'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { KEEPER_CARD_TEXT } from './patchbay-keeper-card'
import { WALK_CARD_TEXT } from './patchbay-walk-card'
import { WALK_FORM_TEXT } from './patchbay-walk-form'
import { WALK_REFUSED_LEAD, walkLawText } from '../../patchbay/patchbay-walk-law'
import { container, makeMockTransport, setUpRack, startEditing } from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('connector paths and walks on the rack', () => {
  setUpRack()

  it('saves a named Goal review to the installed webhook action from the shelf', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const from = 'goal:release.out.criterion_reviewed'
    const to = 'addon:webhook-demo/webhook.in.act:send'
    const snapshot: PatchbaySnapshot = {
      ...makeFixtureSnapshot(),
      outJacks: ['domain:goals.out.phase_changed', from, 'goal:archived.out.completed']
        .map((jack) => ({ jack, produced: true })),
      availableAddons: [{
        runId: 'webhook-demo', installationId: 'webhook', outputs: ['received'], actions: ['send'],
        inPorts: ['refresh', 'act:send'], outPorts: ['received', 'action_completed:send'], outJacks: [],
      }],
    }
    const transport = { ...makeMockTransport(saved), loadSnapshot: vi.fn(async () => ok(snapshot)) }
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: snapshot, transport }), { container })
    })
    await startEditing(container, 'all')
    const rack = within(container)
    const scope = rack.getByRole('combobox', { name: /^목표 신호원/ })
    await act(async () => { fireEvent.change(scope, { target: { value: 'goal:release' } }) })
    expect(rack.queryByTestId('pb-jack-goal:release.out.completed')).toBeNull()
    await act(async () => { fireEvent.click(rack.getByTestId(`pb-jack-${from}`)) })
    await act(async () => { fireEvent.click(rack.getByTestId(`pb-jack-${to}`)) })

    await act(async () => { fireEvent.change(scope, { target: { value: 'goal:archived' } }) })
    expect(rack.getByTestId('pb-jack-goal:archived.out.completed')).toBeTruthy()
    expect(rack.getByTestId(`pb-jack-${from}`)).toBeTruthy()
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    await waitFor(() => expect(saved).toHaveLength(1))
    expect(saved[0]!.toml).toContain(`from = "${from}"\nto = "${to}"`)
    expect(saved[0]!.toml).toContain('operator_authority = true')
  })

  it('shows a mounted schedule on the shelf with only its live outputs', async () => {
    const base = makeFixtureSnapshot()
    const patch = base.patches[0]!
    const snapshot = { ...base, patches: [{ ...patch, mounted: [...(patch.mounted ?? []), 'schedule:radio-clock'] }] }
    const transport = { ...makeMockTransport([]), loadSnapshot: vi.fn(async () => ok(snapshot)) }
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: false, canWrite: true, initialSnapshot: snapshot, transport }), { container })
    })
    await startEditing(container, 'all')

    const schedule = within(within(container).getByTestId('pb-mod-schedule:radio-clock'))
    expect(schedule.getByTestId('pb-jack-schedule:radio-clock.out.tick')).toBeTruthy()
    expect(schedule.getByTestId('pb-jack-schedule:radio-clock.out.all')).toBeTruthy()
    expect(schedule.queryByTestId('pb-jack-schedule:radio-clock.out.completed')).toBeNull()
    expect(schedule.queryByTestId('pb-jack-schedule:radio-clock.out.failed')).toBeNull()
  })

  const connectorCable = (id: string, fromJack: string, toJack: string) =>
    ({ id, fromJack, toJack, wake: 'NOW' as const, whenFilter: 'any', excludeActor: false, gate: null })
  // A patch of `imp`: its connector path, a walk its Tasks run, and a second walk that reviews the walk's answers.
  // What the server says a walk may hold, to an operator: one tool, the two memory modes, and `imp` to borrow.
  const walkVocabulary = { tools: ['masc_web_search'], siteTools: [], memories: ['none', 'digest'], hostKeepers: ['imp'] }
  const mountConnectorPatch = async (
    over: Partial<PatchbayPatch> = {},
    as: {
      readonly isAdmin?: boolean
      readonly snapshot?: Partial<PatchbaySnapshot>
      readonly saved?: Array<{ id: string; toml: string }>
      readonly savePatch?: PatchbayTransport['savePatch']
      readonly deletePatch?: PatchbayTransport['deletePatch']
      readonly cablePassages?: PatchbayTransport['cablePassages']
    } = {},
  ) => {
    const base = makeFixtureSnapshot()
    const patch: PatchbayPatch = {
      ...base.patches[0]!,
      id: 'imp-guests',
      name: 'imp guests',
      operatorAuthority: true,
      utilities: [],
      walks: [
        { id: 'imp-guest', keeper: 'imp', tools: ['masc_web_search'], memory: 'none', review: 'imp-guest-check', sites: [], runtime: null, instructions: 'Answer briefly.' },
        { id: 'imp-guest-check', keeper: 'imp', tools: [], memory: 'digest', review: null, sites: [], runtime: null, instructions: '' },
      ],
      cables: [
        connectorCable('walk-in', 'keeper:imp.out.task_created', 'walk:imp-guest.in.run'),
        connectorCable('guest-in', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn'),
        connectorCable('guest-out', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply'),
      ],
      ...over,
    }
    const snapshot = {
      ...base,
      patches: [{ ...patch, toml: renderPatchToml(patch) }],
      outsideTextPolicy: {
        readable: true, problems: [], effects: [],
        writers: ['guest', 'linked_person', 'stranger', 'bot', 'unknown', 'web', 'workspace_file', 'addon_outside'],
      },
      // The server offers the connector jacks on every Keeper.
      outJacks: [
        ...base.outJacks,
        ...['imp', 'b-1'].flatMap((name) =>
          ['connector_message', 'connector_answer'].map((port) => ({ jack: `keeper:${name}.out.${port}`, produced: true }))),
      ],
      ...as.snapshot,
    }
    const mock = makeMockTransport(as.saved ?? [])
    const transport = {
      ...mock,
      savePatch: as.savePatch ?? mock.savePatch,
      deletePatch: as.deletePatch ?? mock.deletePatch,
      cablePassages: as.cablePassages,
      loadSnapshot: vi.fn(async () => ok(snapshot)),
    }
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: as.isAdmin ?? true, canWrite: true, initialSnapshot: snapshot, transport }), { container })
    })
    return within(container)
  }

  // The header notice can be far above the panel, especially on a phone.
  const expectPanelSaveError = async (reason: string) => {
    const mark = shellToasts.peek().at(-1)?.id ?? 0
    const panel = within(within(container).getByTestId('patchbay-cable-strip'))
    await act(async () => { fireEvent.click(panel.getByRole('button', { name: '패치 저장' })) })
    expect(shellToasts.peek().filter(t => t.id > mark && t.tone === 'error').map(t => t.message))
      .toContainEqual(expect.stringContaining(reason))
  }

  describe('deleting a patch that answers guests', () => {
    const pressDelete = async (rack: ReturnType<typeof within>) => {
      await act(async () => { fireEvent.click(rack.getByTestId('patchbay-delete-btn')) })
    }
    const guestCables = (whenFilter: string) => [
      { ...connectorCable('guest-in', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn'), whenFilter },
      { ...connectorCable('guest-out', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply'), whenFilter },
    ]
    const mountForDelete = async (over: Partial<PatchbayPatch>, deletePatch?: PatchbayTransport['deletePatch']) => {
      const rack = await mountConnectorPatch({ walks: [], revision: 'guests-1', ...over }, { deletePatch })
      await startEditing(container)
      return rack
    }

    it('names the Keeper whose guests lose their answers before the press that deletes, and still deletes', async () => {
      const deletePatch = vi.fn<PatchbayTransport['deletePatch']>(async (id) => ok({ kind: 'deleted' as const, id }))
      const rack = await mountForDelete({ cables: guestCables('writer:guest') }, deletePatch)
      expect(rack.queryByTestId('patchbay-delete-warning')).toBeNull()

      await pressDelete(rack)
      expect(rack.getByTestId('patchbay-delete-warning').textContent).toContain('imp')
      expect(deletePatch).not.toHaveBeenCalled()

      await act(async () => { fireEvent.click(rack.getByTestId('patchbay-delete-cancel')) })
      expect(rack.queryByTestId('patchbay-delete-warning')).toBeNull()

      await pressDelete(rack)
      await pressDelete(rack)
      expect(deletePatch).toHaveBeenCalledWith('imp-guests', 'guests-1')
    })

    it.each([
      ['a patch that is off', { enabled: false, cables: guestCables('writer:guest') }],
      ['a path for linked people alone', { cables: guestCables('writer:linked_person') }],
      ['a message sent to another Keeper’s turn', {
        cables: [connectorCable('crossed', 'keeper:imp.out.connector_message', 'keeper:b-1.in.connector_turn')],
      }],
      ['a patch with no connector cable', {
        cables: [connectorCable('task', 'domain:tasks.out.task_submitted', 'keeper:imp.in.inbox')],
      }],
    ])('asks for the second press without the warning for %s', async (_, over) => {
      const rack = await mountForDelete(over)
      await pressDelete(rack)
      expect(rack.getByTestId('patchbay-delete-btn').dataset.confirm).toBe('true')
      expect(rack.queryByTestId('patchbay-delete-warning')).toBeNull()
    })

    it('warns by the patch that is stored, not by an edit that is not saved', async () => {
      const rack = await mountForDelete({ cables: guestCables('any') })
      await act(async () => { fireEvent.click(rack.getByTestId('patchbay-toggle-enabled')) })
      await pressDelete(rack)
      expect(rack.getByTestId('patchbay-delete-warning').textContent).toContain('imp')
    })
  })

  it('draws a Keeper\'s connector path, and the walk its Tasks run with its reviewer inside its card', async () => {
    const rack = await mountConnectorPatch()

    // 보기 draws what the cables name: the walk, and the one Keeper whose Tasks run it.
    const walk = within(within(rack.getByTestId('pb-zone-walks')).getByTestId('pb-mod-walk:imp-guest'))
    for (const jack of ['walk:imp-guest.in.run', 'walk:imp-guest.out.answered', 'walk:imp-guest.out.blocked', 'walk:imp-guest.out.failed']) {
      expect(walk.getByTestId(`pb-jack-${jack}`)).toBeTruthy()
    }
    // A reviewer takes no cable, so it has no card of its own: the walk it reviews shows what it declares.
    expect(rack.queryByTestId('pb-mod-walk:imp-guest-check')).toBeNull()
    expect(within(walk.getByTestId('pb-walk-card-reviewer-imp-guest')).getByTestId('pb-walk-card-memory-warning-imp-guest-check')).toBeTruthy()

    const keepers = within(rack.getByTestId('pb-mod-keepers'))
    for (const jack of ['out.connector_message', 'in.connector_turn', 'out.connector_answer', 'in.connector_reply']) {
      expect(keepers.getByTestId(`pb-jack-keeper:imp.${jack}`).dataset.wired).toBe('true')
    }
    expect(keepers.getByTestId('pb-jack-keeper:imp.in.connector_turn').getAttribute('aria-label')).toBe('받음 imp 채널 턴')
    expect(keepers.getByTestId('pb-jack-keeper:imp.in.connector_reply').getAttribute('aria-label')).toBe('받음 imp 채널로 답장')

    expect(rack.getByTestId('patchbay-cable-guest-in')).toBeTruthy()
    expect(rack.getByTestId('patchbay-cable-guest-out')).toBeTruthy()

    // A channel turn bypasses the Keeper's inbox, so the Keeper's card lists no wake.
    await act(async () => { fireEvent.click(rack.getByTestId('pb-direct-keeper-imp')) })
    expect(rack.getByTestId('pb-keeper-card-imp').textContent).toContain(KEEPER_CARD_TEXT.noInbound)
    await act(async () => { fireEvent.click(rack.getByTestId('pb-direct-keeper-imp')) })

    // Any Keeper can be wired. Unused outputs fold away as before.
    await startEditing(container, 'all')
    for (const name of ['imp', 'b-1']) {
      expect(rack.getByTestId(`pb-jack-keeper:${name}.in.connector_turn`)).toBeTruthy()
      expect(rack.getByTestId(`pb-jack-keeper:${name}.in.connector_reply`)).toBeTruthy()
    }

    // The original writer and the gate apply independently on each direction.
    for (const id of ['guest-in', 'guest-out']) {
      await act(async () => {
        fireEvent.click(container.querySelector(`[data-testid="patchbay-cable-${id}"] .pb-cable-hit`)!)
      })
      const strip = within(rack.getByTestId('patchbay-cable-strip'))
      expect(strip.queryByLabelText('필터 조건')).toBeNull()
      expect(strip.getByTestId('pb-cable-writers')).toBeTruthy()
      expect(strip.getByTestId('pb-cable-gate-kind')).toBeTruthy()
      expect(strip.queryByTestId('pb-cable-excl')).toBeNull()
    }
  })

  it('edits writer choices and a gate independently on both cables of an owned patch', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const rack = await mountConnectorPatch({
      operatorAuthority: false, access: { editable: true, deletable: true, owner: { id: 'user-1', mine: true } }, walks: [],
      cables: [
        connectorCable('receive', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn'),
        { ...connectorCable('reply', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply'),
          whenFilter: 'writer:guest' },
      ],
    }, { isAdmin: false, saved })
    const selectCable = async (id: string) => {
      await act(async () => { fireEvent.click(rack.getByTestId(`patchbay-cable-${id}`).querySelector('.pb-cable-hit')!) })
      return within(rack.getByTestId('pb-cable-writers'))
    }
    const view = await selectCable('reply')
    expect(view.getByLabelText<HTMLInputElement>('초대받은 손님').checked).toBe(true)
    expect(rack.getByTestId<HTMLFieldSetElement>('pb-cable-writers').disabled).toBe(true)
    await startEditing(container)
    const incoming = await selectCable('receive')
    expect(rack.queryByTestId('pb-slack-mentions')).toBeNull()
    expect(incoming.getAllByRole('checkbox')).toHaveLength(5)
    expect(incoming.queryByText('외부 Add-on')).toBeNull()
    expect(incoming.getByRole('button', { name: '모든 작성자' }).getAttribute('aria-pressed')).toBe('true')
    await act(async () => { fireEvent.click(incoming.getByLabelText('연결된 사람')) })
    // Clearing the last writer must not silently open the cable to everyone.
    expect(incoming.getByLabelText<HTMLInputElement>('연결된 사람').disabled).toBe(true)
    await act(async () => { fireEvent.click(incoming.getByLabelText('초대받은 손님')) })
    expect(incoming.getByLabelText<HTMLInputElement>('연결된 사람').disabled).toBe(false)
    await act(async () => { fireEvent.change(rack.getByTestId('pb-cable-gate-kind'), { target: { value: 'approval_clear' } }) })
    const outgoing = await selectCable('reply')
    expect(outgoing.getByLabelText<HTMLInputElement>('연결된 사람').checked).toBe(false)
    expect(outgoing.getByLabelText<HTMLInputElement>('초대받은 손님').checked).toBe(true)
    expect(rack.getByTestId<HTMLSelectElement>('pb-cable-gate-kind').value).toBe('always_open')
    await act(async () => { fireEvent.click(outgoing.getByRole('button', { name: '모든 작성자' })) })
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(saved).toHaveLength(1)
    const [header, receive, reply] = saved[0]!.toml.split('[[cables]]')
    expect(header).toContain('operator_authority = false')
    expect(receive).toContain('when = "writer:guest,linked_person"')
    expect(receive).toContain('gate = "approval_clear"')
    expect(receive).not.toContain('review =')
    expect(reply).toContain('when = "any"')
    expect(reply).toContain('review = ""')
    expect(reply).not.toContain('gate =')
  })

  it('adds Slack members in selected channels on the request cable only, preserving answer review', async () => {
    resetRelayEnvironmentForTest()
    onTestFinished(resetAuthStateForTests)
    authSession.value = makeSignedInSession({ role: 'admin' })
    const asked: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const request = parseGraphqlRequest(String(input))
      if (request?.op !== 'GateSlackAppChannelsReadQuery') return new Response('{}', { status: 503 })
      asked.push(request.vars)
      return new Response(JSON.stringify({
        data: { gateSlackAppChannels: [{ mappingId: 'C123', name: 'partners' }] },
      }), { status: 200, headers: { 'content-type': 'application/json' } })
    })
    const saved: Array<{ id: string; toml: string }> = []
    const request = connectorCable('receive', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn')
    const answer = connectorCable('reply', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply')
    const rack = await mountConnectorPatch({
      walks: [{ id: 'answer-check', keeper: 'imp', tools: [], memory: 'digest', review: null, sites: [], runtime: null, instructions: '' }],
      cables: [
        { ...request, whenFilter: 'writer:guest,linked_person' },
        { ...answer, whenFilter: 'writer:guest', review: 'answer-check' },
      ],
    }, { saved })
    const select = async (id: string) => {
      await act(async () => { fireEvent.click(rack.getByTestId(`patchbay-cable-${id}`).querySelector('.pb-cable-hit')!) })
    }
    const save = async () => { await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) }) }
    await startEditing(container)
    await select('reply')
    expect(rack.queryByTestId('pb-slack-mentions')).toBeNull()
    await select('receive')
    expect(asked).toEqual([])
    const panel = () => within(rack.getByTestId('pb-slack-mentions'))
    await act(async () => { fireEvent.click(panel().getByRole('button', { name: '채널과 멤버 지정' })) })
    await waitFor(() => expect(panel().getByRole('button', { name: '#partners' })).toBeTruthy())
    expect(asked).toEqual([{ keeper: 'imp' }])
    expect(panel().queryByRole('button', { name: '모든 채널' })).toBeNull()
    await select('reply')
    expect(rack.queryByTestId('pb-slack-mentions')).toBeNull()
    await expectPanelSaveError('멘션을 받을 Slack 채널')
    expect(saved).toHaveLength(0)
    await act(async () => { fireEvent.click(panel().getByRole('button', { name: '#partners' })) })
    const enter = async (value: string) => {
      await act(async () => { fireEvent.change(panel().getByLabelText('사람·봇의 Slack 멤버 ID'), { target: { value } }) })
    }
    const maxMember = 'W' + '2'.repeat(63)
    const maxChannel = 'G' + '1'.repeat(63)
    for (const invalid of ['U123,U123', 'U123 W456', 'U123\nW456', 'B0123', 'A0123', 'U123,' + maxMember + '0']) {
      await enter(invalid)
      await save()
      expect(saved).toHaveLength(0)
    }
    const append = async (label: string, text: string) => {
      for (const char of text) {
        const field = panel().getByLabelText<HTMLTextAreaElement>(label)
        await act(async () => { fireEvent.change(field, { target: { value: field.value + char } }) })
      }
    }
    await enter('U123')
    await append('사람·봇의 Slack 멤버 ID', ' W456')
    await save()
    expect(saved).toHaveLength(0)
    const typeChannel = async (value: string) => {
      await act(async () => { fireEvent.change(panel().getByLabelText('채널 ID'), { target: { value } }) })
    }
    await enter('U123, W456')
    await typeChannel('C123,' + maxChannel + '0')
    await save()
    expect(saved).toHaveLength(0)
    expect(panel().getByLabelText('채널 ID').getAttribute('aria-invalid')).toBe('true')
    await typeChannel('C123:U777')
    await save()
    expect(saved).toHaveLength(0)
    expect(panel().getByLabelText<HTMLTextAreaElement>('사람·봇의 Slack 멤버 ID').value).toBe('U123, W456')
    await typeChannel('G456')
    await append('채널 ID', ' C777')
    await save()
    expect(saved).toHaveLength(0)
    // Adding a known channel must not silently drop an invalid one.
    await act(async () => { fireEvent.click(panel().getByRole('button', { name: '#partners' })) })
    await save()
    expect(saved).toHaveLength(0)
    await typeChannel(` C123, ${maxChannel} `)
    await enter(`U123, ${maxMember}`)
    await act(async () => { fireEvent.click(rack.getByRole('button', { name: /^답장 설정 열기 · reply/ })) })
    expect(rack.queryByTestId('pb-slack-mentions')).toBeNull()
    expect(rack.getByTestId<HTMLSelectElement>('pb-cable-review').value).toBe('answer-check')
    expect(saved).toHaveLength(0)
    await select('receive')
    await save()
    expect(saved).toHaveLength(1)
    const parsed = parseToml(saved[0]!.toml)
    expect(parsed.patch).toMatchObject({ operator_authority: true })
    expect(parsed.cables).toMatchObject([
      { id: 'receive', when: `writer:guest,linked_person;slack_mention:C123,${maxChannel}:U123,${maxMember}` },
      { id: 'reply', when: 'writer:guest', review: 'answer-check' },
    ])
  })

  it('opens the saved bot rules for the receiving Keeper without replacing the draft or its guest filters', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const request = connectorCable('receive', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn')
    const answer = connectorCable('reply', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply')
    const botRule = { keeper: 'imp', writers: ['bot'], ask: ['posts_elsewhere'] }
    const rack = await mountConnectorPatch({
      enabled: true, walks: [], outsideText: [botRule, { keeper: 'b-1', writers: ['bot'], ask: ['runs_code'] }],
      cables: [
        { ...request, whenFilter: 'writer:guest;slack_mention:C123:U123' },
        { ...answer, whenFilter: 'writer:guest' },
      ],
    }, { saved, snapshot: {
      configuredKeeperNames: ['b-1', 'imp'],
      outsideTextPolicy: { readable: true, problems: [], writers: ['guest', 'bot'], effects: ['posts_elsewhere', 'runs_code'] },
    } })
    await startEditing(container)
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-cable-receive').querySelector('.pb-cable-hit')!) })
    const member = () => rack.getByLabelText<HTMLTextAreaElement>('사람·봇의 Slack 멤버 ID')
    await act(async () => { fireEvent.change(member(), { target: { value: 'U123,U456' } }) })
    const inspect = () => act(async () => { fireEvent.click(rack.getByRole('button', { name: '저장된 봇 승인 범위 보기' })) })
    await inspect()
    const scope = within(rack.getByRole('group', { name: '저장된 승인 범위' }))
    const keeper = () => scope.getByLabelText<HTMLSelectElement>('승인 범위를 볼 Keeper')
    const writer = () => scope.getByLabelText<HTMLSelectElement>('승인 범위를 볼 글의 출처')
    expect(document.activeElement).toBe(rack.getByRole('button', { name: '저장된 승인 범위 보기' }))
    expect(keeper().value).toBe('imp')
    expect(writer().value).toBe('bot')
    expect(scope.getByText('다른 대화에 게시').closest('p')?.textContent).toContain('imp guests')
    expect(scope.getByText(/선택하지 않은 작업/).textContent).toContain('코드 실행')
    await act(async () => { fireEvent.change(keeper(), { target: { value: 'b-1' } }) })
    expect(scope.getByText('코드 실행')).toBeDefined()
    await act(async () => { fireEvent.change(writer(), { target: { value: 'guest' } }) })
    await inspect()
    expect(keeper().value).toBe('imp')
    expect(writer().value).toBe('bot')
    expect(member().value).toBe('U123,U456')
    expect(saved).toHaveLength(0)
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(parseToml(saved[0]!.toml)).toMatchObject({
      outside_text: [botRule, { keeper: 'b-1', writers: ['bot'], ask: ['runs_code'] }],
      cables: [{ when: 'writer:guest;slack_mention:C123:U123,U456' }, { when: 'writer:guest' }],
    })
  })

  it.each([true, false])('starts a bot rule only from a complete saved view (complete=%s)', async complete => {
    const saved: Array<{ id: string; toml: string }> = []
    const request = connectorCable('receive', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn')
    const answer = connectorCable('reply', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply')
    const existing = { keeper: 'imp', writers: ['stranger'], ask: ['posts_elsewhere'] }
    const rack = await mountConnectorPatch({
      enabled: true, walks: [], outsideText: [existing],
      cables: [
        { ...request, whenFilter: 'writer:guest;slack_mention:C123:U123' },
        { ...answer, whenFilter: 'writer:guest' },
      ],
    }, { saved, snapshot: {
      configuredKeeperNames: ['b-1', 'imp'],
      outsideTextPolicy: {
        readable: true, problems: complete ? [] : ['unreadable patch'],
        writers: ['stranger', 'guest', 'bot'], effects: ['posts_elsewhere', 'runs_code'],
      },
    } })
    await startEditing(container)
    const click = (element: Element) => act(async () => { fireEvent.click(element) })
    await click(rack.getByTestId('patchbay-cable-receive').querySelector('.pb-cable-hit')!)
    await click(rack.getByRole('button', { name: '저장된 봇 승인 범위 보기' }))
    const scope = within(rack.getByRole('group', { name: '저장된 승인 범위' }))
    const start = () => scope.queryByRole('button', { name: '이 패치에 ‘봇’ 규칙 작성' })
    if (!complete) {
      expect(scope.getByRole('note')).toBeDefined()
      expect(start()).toBeNull()
      expect(saved).toHaveLength(0)
      return
    }
    await click(start()!)
    const keeper = rack.getByRole<HTMLSelectElement>('combobox', { description: /패치에 추가/ })
    expect(document.activeElement).toBe(keeper)
    expect(keeper.value).toBe('imp')
    const rule = within(keeper.closest<HTMLElement>('.pb-approval-row')!)
    expect(rule.getByRole<HTMLInputElement>('checkbox', { name: '봇' }).checked).toBe(true)
    const append = rule.getByRole<HTMLButtonElement>('button', { name: '패치에 추가' })
    expect(append.disabled).toBe(true)
    expect(start()).toBeNull()
    await click(rule.getByRole('checkbox', { name: '다른 대화에 게시' }))
    await click(append)
    expect(start()).toBeNull()
    expect(saved).toHaveLength(0)
    await click(rack.getByTestId('patchbay-save-btn'))
    expect(saved).toHaveLength(1)
    expect(parseToml(saved[0]!.toml)).toMatchObject({
      outside_text: [existing, { keeper: 'imp', writers: ['bot'], ask: ['posts_elsewhere'] }],
      cables: [{ when: 'writer:guest;slack_mention:C123:U123' }, { when: 'writer:guest' }],
    })
  })

  it('permits a partial route while off but requires the same Keeper to enable it', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const crossed = connectorCable('partial', 'keeper:imp.out.connector_message', 'keeper:b-1.in.connector_turn')
    const other = connectorCable('other', 'domain:tasks.out.task_submitted', 'keeper:imp.in.inbox')
    const rack = await mountConnectorPatch({
      enabled: false, revision: 'partial-a', walks: [], cables: [crossed, other],
    }, { saved })
    await startEditing(container)
    const click = (id: string) => act(async () => { fireEvent.click(rack.getByTestId(id)) })
    await click('pb-flow-chip-2')
    await click('pb-wake-CARRY')
    await click('patchbay-toggle-enabled')
    await click('patchbay-save-btn')
    expect(rack.getByTestId('patchbay-error').textContent).toContain('같은 Keeper')
    expect(saved).toEqual([])
    await click('patchbay-toggle-enabled')
    await click('patchbay-save-btn')
    await waitFor(() => expect(saved).toHaveLength(1))
    expect(parseToml(saved[0]!.toml)).toMatchObject({
      patch: { enabled: false },
      cables: [{ from: crossed.fromJack, to: crossed.toJack }, { id: other.id, wake: 'carry' }],
    })
  })

  it('does not save an inbound guest list on the answer and keeps its writer choice on removal', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const receive = connectorCable('receive', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn')
    const reply = connectorCable('reply', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply')
    const whenFilter = 'writer:guest;slack_mention:C123:U123'
    const rack = await mountConnectorPatch({
      enabled: false, revision: 'a1', walks: [], cables: [receive, { ...reply, whenFilter }],
    }, { saved })
    await startEditing(container)
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-toggle-enabled')) })
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(rack.getByTestId('patchbay-error').textContent).toContain('메시지를 받는 연결에서만')
    expect(saved).toEqual([])
    await act(async () => { fireEvent.click(rack.getByRole('button', { name: '허용 목록 끄기' })) })
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    await waitFor(() => expect(saved).toHaveLength(1))
    expect(parseToml(saved[0]!.toml).cables).toMatchObject([{ when: 'any' }, { when: 'writer:guest' }])
  })

  it('can stop an existing oversized selection but cannot smuggle an edited list into the same save', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const oversized = 'W' + '1'.repeat(64)
    const members = 'U123,' + oversized
    const request = connectorCable('receive', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn')
    const answer = connectorCable('reply', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply')
    const whenFilter = 'writer:guest;slack_mention:C123:' + members
    const rack = await mountConnectorPatch({
      enabled: true, revision: 'active-1', walks: [],
      cables: [{ ...request, whenFilter }, { ...answer, whenFilter: 'writer:guest' }],
    }, { saved })
    await startEditing(container)
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-toggle-enabled')) })
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-cable-receive').querySelector('.pb-cable-hit')!) })
    const change = (value: string) => act(async () => {
      fireEvent.change(rack.getByLabelText('사람·봇의 Slack 멤버 ID'), { target: { value } })
    })
    const save = () => act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    await change(members + '2')
    await save()
    expect(saved).toHaveLength(0)
    await change(members)
    await save()
    expect(saved).toHaveLength(1)
    expect(parseToml(saved[0]!.toml)).toMatchObject({
      patch: { enabled: false },
      cables: [{ when: whenFilter }, { when: 'writer:guest' }],
    })
  })

  it('points to the matching answer when the Keeper cannot reply to a listed guest', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const receive = connectorCable('receive', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn')
    const reply = connectorCable('reply', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply')
    const other = connectorCable('other', 'keeper:b-1.out.connector_answer', 'keeper:b-1.in.connector_reply')
    const rack = await mountConnectorPatch({
      walks: [], cables: [
        { ...receive, whenFilter: 'writer:guest;slack_mention:C123:U123' },
        { ...reply, whenFilter: 'writer:linked_person' },
        { ...other, whenFilter: 'writer:guest' },
      ],
    }, { saved })
    await startEditing(container)
    const openRequest = () => act(async () => {
      fireEvent.click(rack.getByTestId('patchbay-cable-receive').querySelector('.pb-cable-hit')!)
    })
    await openRequest()
    expect(rack.getByText(/답장 케이블이 모두 손님을 제외합니다/)).toBeDefined()
    expect(rack.queryByRole('button', { name: /^답장 설정 열기 · other/ })).toBeNull()
    await act(async () => { fireEvent.click(rack.getByRole('button', { name: /^답장 설정 열기 · reply/ })) })
    await act(async () => { fireEvent.click(within(rack.getByTestId('pb-cable-writers')).getByLabelText('초대받은 손님')) })
    await openRequest()
    expect(rack.queryByText(/답장 케이블이 모두 손님을 제외합니다/)).toBeNull()
    expect(rack.getByRole('button', { name: /^답장 설정 열기 · reply.*초대받은 손님/ })).toBeDefined()
    expect(saved).toHaveLength(0)
  })

  it('removes only the mention list from a stored request cable', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const request = connectorCable('receive', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn')
    const answer = connectorCable('reply', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply')
    const rack = await mountConnectorPatch({
      walks: [], cables: [
        { ...request, whenFilter: 'writer:guest;slack_mention:C123:U123' },
        { ...answer, whenFilter: 'writer:guest' },
      ],
    }, { saved })
    await startEditing(container)
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-cable-receive').querySelector('.pb-cable-hit')!) })
    const panel = within(rack.getByTestId('pb-slack-mentions'))
    expect(panel.getByLabelText<HTMLTextAreaElement>('채널 ID').value).toBe('C123')
    expect(panel.getByLabelText<HTMLTextAreaElement>('사람·봇의 Slack 멤버 ID').value).toBe('U123')
    await act(async () => { fireEvent.click(panel.getByRole('button', { name: '허용 목록 끄기' })) })
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(parseToml(saved[0]!.toml).cables).toMatchObject([
      { id: 'receive', when: 'writer:guest' }, { id: 'reply', when: 'writer:guest' },
    ])
  })

  it('picks the channels whose posts call the owner, and offers the jack to an operator only', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const calls = connectorCable('calls', 'keeper:imp.out.owner_mention', 'keeper:imp.in.inbox')
    const rack = await mountConnectorPatch({ walks: [], cables: [{ ...calls, whenFilter: 'channel:any' }] }, { saved })
    await startEditing(container)
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-cable-calls').querySelector('.pb-cable-hit')!) })
    const strip = within(rack.getByTestId('patchbay-cable-strip'))
    expect(strip.queryByLabelText('필터 조건')).toBeNull()
    expect(strip.queryByTestId('pb-cable-writers')).toBeNull()
    expect(strip.queryByTestId('pb-cable-excl')).toBeNull()
    expect(strip.queryByTestId('pb-wake-AT_TICK')).toBeNull()
    expect(strip.getByRole('button', { name: '모든 채널' }).getAttribute('aria-pressed')).toBe('true')
    for (const invalid of ['D123', 'C123,C123', 'G' + '1'.repeat(64)]) {
      await act(async () => { fireEvent.change(strip.getByLabelText('채널 ID'), { target: { value: invalid } }) })
      await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
      expect(saved).toHaveLength(0)
      expect(strip.getByLabelText<HTMLTextAreaElement>('채널 ID').value).toBe(invalid)
    }
    await act(async () => { fireEvent.change(strip.getByLabelText('채널 ID'), { target: { value: 'c0123456789, G0987' } }) })
    expect(strip.getByLabelText<HTMLTextAreaElement>('채널 ID').value).toBe('c0123456789, G0987')
    expect(strip.getByRole('button', { name: '모든 채널' }).getAttribute('aria-pressed')).toBe('false')
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(parseToml(saved[0]!.toml)).toMatchObject({
      patch: { operator_authority: true },
      cables: [{ from: 'keeper:imp.out.owner_mention', when: 'channel:C0123456789,G0987' }],
    })
  })

  it('keeps channel labels and settings with their own app when two teams use the same channel id', async () => {
    resetRelayEnvironmentForTest()
    onTestFinished(resetAuthStateForTests)
    authSession.value = makeSignedInSession({ role: 'admin' })
    const asked: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const request = parseGraphqlRequest(String(input))
      if (request?.op !== 'GateSlackAppChannelsReadQuery') return new Response('{}', { status: 503 })
      asked.push(request.vars)
      const name = request.vars['keeper'] === 'imp' ? 'general' : 'builds'
      return new Response(JSON.stringify({
        data: { gateSlackAppChannels: [{ mappingId: 'C0123456789', name }] },
      }), { status: 200, headers: { 'content-type': 'application/json' } })
    })
    const calls = connectorCable('calls', 'keeper:imp.out.owner_mention', 'keeper:imp.in.inbox')
    const other = connectorCable('other', 'keeper:b-1.out.owner_mention', 'keeper:b-1.in.inbox')
    const rack = await mountConnectorPatch({
      walks: [], cables: [
        { ...calls, whenFilter: 'channel:C0123456789,G0987' },
        { ...other, whenFilter: 'channel:C0123456789' },
      ],
    })
    await waitFor(() => expect(rack.getByTestId('pb-flow-chip-1').textContent).toContain('채널 #general, G0987'))
    expect(rack.getByTestId('pb-flow-chip-2').textContent).toContain('채널 #builds')
    expect(asked).toHaveLength(2)
    expect(asked).toEqual(expect.arrayContaining([{ keeper: 'imp' }, { keeper: 'b-1' }]))
    await act(async () => { fireEvent.click(rack.getByTestId('pb-flow-chip-1')) })
    const settings = rack.getByTestId('pb-cable-channels')
    expect(settings.textContent).toContain('채널 #general, G0987')
    expect(within(settings).queryByRole('button')).toBeNull()
  })

  it('saves a new owner-mention cable only after its channels are chosen', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const read = vi.fn<NonNullable<PatchbayTransport['cablePassages']>>(() => new Promise(() => {}))
    const stored = connectorCable('reply', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply')
    const { savePatch } = makeMockTransport(saved)
    const rack = await mountConnectorPatch({ walks: [], cables: [stored] }, {
      savePatch, cablePassages: read, snapshot: { configuredKeeperNames: ['imp'] },
    })
    await startEditing(container, 'all')
    await act(async () => { fireEvent.click(rack.getByTestId('pb-expand-keepers')) })
    await act(async () => { fireEvent.click(rack.getByTestId('pb-jack-keeper:imp.out.owner_mention')) })
    await act(async () => { fireEvent.click(rack.getByTestId('pb-jack-keeper:imp.in.inbox')) })
    const every = () => within(rack.getByTestId('pb-cable-channels')).getByRole('button', { name: '모든 채널' })
    expect(every().getAttribute('aria-pressed')).toBe('false')
    await expectPanelSaveError('주인을 부른 글을 받을 채널을 고르세요')
    expect(savePatch).not.toHaveBeenCalled()
    const channelGroup = (description: RegExp) => within(rack.getByTestId('patchbay-cable-strip'))
      .getByRole('group', { name: '주인을 부른 글을 받을 채널', description })
    expect(channelGroup(/채널을 고르세요/)).toBe(rack.getByTestId('pb-cable-channels'))
    const trace = rack.getByRole('button', { name: '신호 추적' })
    await act(async () => { fireEvent.click(trace) })
    const picker = rack.getByRole('combobox', { name: '통과 기록을 읽을 저장된 연결' })
    await act(async () => { fireEvent.change(picker, { target: { value: stored.id } }) })
    expect(read).toHaveBeenCalledTimes(1)
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(saved).toEqual([])
    expect(read.mock.calls[0]![5]?.aborted).toBe(true)
    expect(trace.getAttribute('aria-expanded')).toBe('false')
    expect(rack.getByTestId('patchbay-error').textContent).toContain('주인을 부른 글을 받을 채널을 고르세요')
    await act(async () => { fireEvent.click(every()) })
    expect(channelGroup(/^$/)).toBe(rack.getByTestId('pb-cable-channels'))
    await act(async () => { fireEvent.click(rack.getByTestId('pb-cable-save-patch')) })
    expect(savePatch).toHaveBeenCalledTimes(1)
    expect(saved[0]!.toml).toContain('when = "channel:any"')
  })

  it('keeps unrecognized writer filters intact while editing a gate', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const rack = await mountConnectorPatch({
      cables: [
        { ...connectorCable('in', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn'),
          whenFilter: 'writer:guest,future' },
        connectorCable('out', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply'),
      ],
    }, { saved })
    await startEditing(container)
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-cable-in').querySelector('.pb-cable-hit')!) })
    expect(rack.getByTestId('pb-cable-writers').textContent).toContain('writer:guest,future')
    expect(within(rack.getByTestId('pb-cable-writers')).queryByRole('checkbox')).toBeNull()
    await act(async () => { fireEvent.change(rack.getByTestId('pb-cable-gate-kind'), { target: { value: 'always_closed' } }) })
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(saved[0]!.toml).toContain('when = "writer:guest,future"')
    expect(saved[0]!.toml).toContain('gate = "false"')
  })

  it('keeps the card and jacks of a reviewer a cable touches, which a patch that is switched off may hold', async () => {
    // The server holds only a patch that is switched on to the walk laws, so this one arrives as it was written.
    const rack = await mountConnectorPatch({
      enabled: false,
      cables: [
        connectorCable('walk-in', 'keeper:imp.out.task_created', 'walk:imp-guest.in.run'),
        connectorCable('check-out', 'walk:imp-guest-check.out.answered', 'keeper:imp.in.inbox'),
      ],
    })

    const reviewer = within(rack.getByTestId('pb-mod-walk:imp-guest-check'))
    expect(reviewer.getByTestId('pb-jack-walk:imp-guest-check.out.answered').dataset.wired).toBe('true')
    expect(rack.getByTestId('patchbay-cable-check-out')).toBeTruthy()
    // The walk it reviews still says who reviews it.
    expect(within(rack.getByTestId('pb-mod-walk:imp-guest')).getByTestId('pb-walk-card-reviewer-imp-guest')).toBeTruthy()
  })

  it('lets an operator start a walk, write what it declares, plug its cables and a connector path, and save the patch', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const rack = await mountConnectorPatch(
      { operatorAuthority: false, walks: [], cables: [] },
      { saved, snapshot: { walkVocabulary, configuredKeeperNames: ['imp', 'b-1'] } },
    )
    // A patch with no cable opens in 편집.
    expect(rack.getByTestId('pb-mode-toggle').dataset.mode).toBe('edit')
    const startWalk = async (id: string) => {
      await act(async () => { fireEvent.click(rack.getByTestId('pb-add-menu-btn')) })
      await act(async () => { fireEvent.click(rack.getByTestId('pb-add-walk')) })
      await act(async () => { fireEvent.input(rack.getByTestId('pb-walk-create-id'), { target: { value: id } }) })
      await act(async () => { fireEvent.submit(rack.getByTestId('pb-walk-create-form')) })
    }
    const plug = async (from: string, to: string) => {
      await act(async () => { fireEvent.click(rack.getByTestId(`pb-jack-${from}`)) })
      await act(async () => { fireEvent.click(rack.getByTestId(`pb-jack-${to}`)) })
    }

    // A walk is written on the shelf: adding one from another view brings the shelf back with the form.
    await act(async () => { fireEvent.click(rack.getByTestId('pb-view-diagram')) })
    expect(rack.queryByTestId('patchbay-chassis')).toBeNull()
    // The form holds an id the patch's cables can name, and says why it starts no walk.
    await startWalk('Imp Guest')
    expect(rack.getByTestId('pb-view-shelf').getAttribute('aria-pressed')).toBe('true')
    expect(rack.getByTestId('pb-walk-create-problem').textContent).toBe(WALK_FORM_TEXT.idNotSlug)
    expect(rack.queryByTestId('pb-mod-walk:Imp Guest')).toBeNull()
    await act(async () => { fireEvent.input(rack.getByTestId('pb-walk-create-id'), { target: { value: 'imp-guest' } }) })
    await act(async () => { fireEvent.submit(rack.getByTestId('pb-walk-create-form')) })
    expect(rack.queryByTestId('pb-walk-create-form')).toBeNull()

    // The walk's form offers what the server says a walk may hold.
    const form = within(rack.getByTestId('pb-walk-form-imp-guest'))
    expect([...form.getByTestId<HTMLSelectElement>('pb-walk-form-imp-guest-keeper').options].map((o) => o.value)).toEqual(['imp'])
    await act(async () => { fireEvent.click(form.getByTestId('pb-walk-form-imp-guest-tool-masc_web_search')) })
    await act(async () => {
      fireEvent.input(form.getByTestId('pb-walk-form-imp-guest-instructions'), { target: { value: 'Answer briefly.\nName no one.' } })
    })

    // A second walk of the same id is not started; one of another id becomes the first one's reviewer.
    await startWalk('imp-guest')
    expect(rack.getByTestId('pb-walk-create-problem').textContent).toBe(WALK_FORM_TEXT.idTaken)
    await act(async () => { fireEvent.input(rack.getByTestId('pb-walk-create-id'), { target: { value: 'imp-guest-check' } }) })
    await act(async () => { fireEvent.submit(rack.getByTestId('pb-walk-create-form')) })
    await act(async () => {
      fireEvent.change(rack.getByTestId('pb-walk-form-imp-guest-check-memory'), { target: { value: 'digest' } })
    })
    expect(rack.getByTestId('pb-walk-card-memory-warning-imp-guest-check')).toBeTruthy()
    await act(async () => {
      fireEvent.change(rack.getByTestId('pb-walk-form-imp-guest-review'), { target: { value: 'imp-guest-check' } })
    })
    // A reviewer takes no cable, so its strip keeps its form and offers no jack.
    expect(rack.getByTestId('pb-walk-form-imp-guest-check')).toBeTruthy()
    expect(rack.queryByTestId('pb-jack-walk:imp-guest-check.in.run')).toBeNull()

    // The end of a Keeper's turn runs the walk, and its answer wakes the Keeper.
    await act(async () => { fireEvent.click(rack.getByTestId('pb-expand-keepers')) })
    await plug('keeper:imp.out.turn_closed', 'walk:imp-guest.in.run')
    await plug('walk:imp-guest.out.answered', 'keeper:imp.in.inbox')

    // The connector inputs stay visible across Keepers. Only the matching pair is a legal target.
    expect(rack.getByTestId('pb-jack-keeper:b-1.out.connector_message')).toBeTruthy()
    expect(rack.getByTestId('pb-jack-keeper:imp.in.connector_turn')).toBeTruthy()
    await act(async () => { fireEvent.click(rack.getByTestId('pb-jack-keeper:imp.out.connector_message')) })
    expect(rack.getByTestId('pb-jack-keeper:imp.in.connector_turn').dataset.compat).toBe('yes')
    expect(rack.getByTestId('pb-jack-keeper:imp.in.connector_reply').dataset.compat).toBe('no')
    expect(rack.getByTestId('pb-jack-keeper:b-1.in.connector_turn').dataset.compat).toBe('no')
    await act(async () => { fireEvent.click(rack.getByTestId('pb-jack-keeper:imp.in.connector_turn')) })
    await plug('keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply')

    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(saved).toHaveLength(1)
    const toml = saved[0]!.toml
    expect(toml).toContain('operator_authority = true')
    expect(toml).toContain([
      '[[walks]]',
      'id = "imp-guest"',
      'keeper = "imp"',
      'tools = ["masc_web_search"]',
      'memory = "none"',
      'review = "imp-guest-check"',
      'instructions = "Answer briefly.\\nName no one."',
    ].join('\n'))
    expect(toml).toContain(['[[walks]]', 'id = "imp-guest-check"', 'keeper = "imp"', 'tools = []', 'memory = "digest"', 'instructions = ""'].join('\n'))
    for (const [from, to] of [
      ['keeper:imp.out.turn_closed', 'walk:imp-guest.in.run'],
      ['walk:imp-guest.out.answered', 'keeper:imp.in.inbox'],
      ['keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn'],
      ['keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply'],
    ]) {
      expect(toml).toContain(`from = "${from}"\nto = "${to}"`)
    }
  })

  it('says in Korean which walk laws refused a save, on the walk each is about, until the draft changes', async () => {
    const savePatch = vi.fn<PatchbayTransport['savePatch']>(async () => ok({
      kind: 'walk_refused',
      refusals: [
        { law: 'DUPLICATE_WALK', about: { kind: 'walk', walk: 'imp-guest' } },
        // A walk declared twice breaks the host law once for each declaration: one sentence.
        { law: 'HOST_NOT_OPERATOR', about: { kind: 'walk', walk: 'imp-guest' } },
        { law: 'HOST_NOT_OPERATOR', about: { kind: 'walk', walk: 'imp-guest' } },
        { law: 'CONNECTOR_REPLY_OTHER_INPUT', about: { kind: 'keeper_cables', keeper: 'imp' } },
      ],
    }))
    const rack = await mountConnectorPatch({}, { savePatch, snapshot: { walkVocabulary } })
    await startEditing(container, 'all')
    const setReviewer = async (value: string) => {
      await act(async () => {
        fireEvent.change(rack.getByTestId('pb-walk-form-imp-guest-review'), { target: { value } })
      })
    }
    await setReviewer('')
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(savePatch).toHaveBeenCalledTimes(1)

    // The alert lists every refusal with what it is about; the walk's strip lists its own.
    expect(rack.getByTestId('patchbay-error').textContent).toContain([
      WALK_REFUSED_LEAD,
      `walk imp-guest · ${walkLawText('DUPLICATE_WALK')}`,
      `walk imp-guest · ${walkLawText('HOST_NOT_OPERATOR')}`,
      `Keeper imp · ${walkLawText('CONNECTOR_REPLY_OTHER_INPUT')}`,
    ].join(' '))
    expect([...rack.getByTestId('pb-walk-refusals-imp-guest').querySelectorAll('li')].map((li) => li.textContent)).toEqual([
      walkLawText('DUPLICATE_WALK'),
      walkLawText('HOST_NOT_OPERATOR'),
    ])
    expect(rack.queryByTestId('pb-walk-refusals-imp-guest-check')).toBeNull()
    // The draft was not saved and is still the operator's to fix.
    expect(rack.getByTestId<HTMLSelectElement>('pb-walk-form-imp-guest-review').value).toBe('')

    // The refusals were about the draft that was sent: an edit takes them off the strip.
    await setReviewer('imp-guest-check')
    expect(rack.queryByTestId('pb-walk-refusals-imp-guest')).toBeNull()
  })

  it('removes a walk with its cables, and the walk it reviewed says the patch no longer declares it', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const rack = await mountConnectorPatch({}, { saved, snapshot: { walkVocabulary } })
    await startEditing(container, 'all')

    // While an operator edits, the reviewer has a strip of its own to be written in.
    await act(async () => { fireEvent.click(rack.getByTestId('pb-walk-remove-imp-guest-check')) })
    expect(rack.queryByTestId('pb-mod-walk:imp-guest-check')).toBeNull()
    expect(rack.getByTestId('pb-walk-form-imp-guest-review-note').textContent).toContain(WALK_CARD_TEXT.reviewerUndeclared)
    expect(rack.getByTestId<HTMLSelectElement>('pb-walk-form-imp-guest-review').value).toBe('imp-guest-check')

    await act(async () => { fireEvent.click(rack.getByTestId('pb-walk-remove-imp-guest')) })
    expect(rack.queryByTestId('pb-mod-walk:imp-guest')).toBeNull()
    // With no walk left, the shelf shows the empty walk slot.
    expect(within(rack.getByTestId('pb-zone-walks')).getByTestId('pb-walk-blank').textContent).toContain('비어 있음')
    expect(rack.queryByTestId('patchbay-cable-walk-in')).toBeNull()
    // The connector path names no walk, so it stays.
    expect(rack.getByTestId('patchbay-cable-guest-in')).toBeTruthy()
    expect(rack.getByTestId('patchbay-cable-guest-out')).toBeTruthy()

    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(saved[0]!.toml).not.toContain('[[walks]]')
    expect(saved[0]!.toml).not.toContain('walk:imp-guest')
    expect(saved[0]!.toml).toContain('from = "keeper:imp.out.connector_message"')
  })

  it('names on the answer cable the walk that checks a channel answer, and keeps that walk off the cables', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const rack = await mountConnectorPatch({
      walks: [{ id: 'guest-answer-check', keeper: 'imp', tools: [], memory: 'digest', review: null, sites: [], runtime: null, instructions: '' }],
      cables: [
        connectorCable('guest-in', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn'),
        { ...connectorCable('guest-out', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply'), review: 'guest-answer-check' },
      ],
    }, { saved, snapshot: { walkVocabulary } })
    const pick = async (cableId: string) => {
      await act(async () => {
        fireEvent.click(container.querySelector(`[data-testid="patchbay-cable-${cableId}"] .pb-cable-hit`)!)
      })
    }
    const review = () => rack.getByTestId<HTMLSelectElement>('pb-cable-review')

    // 보기: the answer cable's strip names its reviewer and changes nothing.
    await pick('guest-out')
    expect(review().value).toBe('guest-answer-check')
    expect(review().disabled).toBe(true)
    const scopeId = review().getAttribute('aria-describedby')!
    expect(within(rack.getByTestId('patchbay-cable-strip')).getByRole('note').id).toBe(scopeId)
    // Only the channel answer names a reviewer.
    await pick('guest-in')
    expect(rack.queryByTestId('pb-cable-review')).toBeNull()
    expect(document.getElementById(scopeId)).toBeNull()

    // The reviewer is in use though no cable touches it, and it takes no cable, so its strip offers no jack.
    await startEditing(container, 'all')
    const reviewer = rack.getByTestId('pb-mod-walk:guest-answer-check')
    expect(reviewer.dataset.unused).toBe('false')
    expect(within(reviewer).queryByTestId('pb-jack-walk:guest-answer-check.in.run')).toBeNull()

    // Removing it leaves its name on the cable until the operator picks another or none.
    await act(async () => { fireEvent.click(rack.getByTestId('pb-walk-remove-guest-answer-check')) })
    await pick('guest-out')
    expect(review().disabled).toBe(false)
    expect(review().value).toBe('guest-answer-check')
    expect(within(review()).getByText('guest-answer-check (패치에 없음)')).toBeTruthy()
    await act(async () => { fireEvent.change(review(), { target: { value: '' } }) })
    expect(review().hasAttribute('aria-describedby')).toBe(false)

    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    const { cables } = parseToml(saved[0]!.toml)
    expect(cables).toContainEqual(expect.objectContaining({ from: 'keeper:imp.out.connector_answer', review: '' }))
    expect(cables).not.toContainEqual(expect.objectContaining({ review: 'guest-answer-check' }))
  })

  it('shows an operator the empty walk slot of a patch with no walk and starts a walk from it', async () => {
    const rack = await mountConnectorPatch(
      { operatorAuthority: false, walks: [], cables: [] },
      { snapshot: { walkVocabulary, configuredKeeperNames: ['imp', 'b-1'] } },
    )
    // A patch with no cable opens in 편집.
    const toggle = rack.getByTestId('pb-mode-toggle')
    expect(toggle.dataset.mode).toBe('edit')
    expect(within(rack.getByTestId('pb-zone-walks')).getByTestId('pb-walk-blank').textContent).toContain('비어 있음')

    // 보기 shows only what the patch uses, so the slot is not there.
    await act(async () => { fireEvent.click(toggle) })
    expect(toggle.dataset.mode).toBe('view')
    expect(rack.queryByTestId('pb-zone-walks')).toBeNull()
    await act(async () => { fireEvent.click(toggle) })
    expect(toggle.dataset.mode).toBe('edit')

    await act(async () => { fireEvent.click(rack.getByTestId('pb-walk-blank-create')) })
    expect(rack.getByTestId('pb-walk-create-form')).toBeTruthy()
    expect(rack.queryByTestId('pb-walk-blank')).toBeNull()
    // The button is gone with its card, so the form takes the focus.
    expect(document.activeElement).toBe(rack.getByTestId('pb-walk-create-id'))

    await act(async () => { fireEvent.input(rack.getByTestId('pb-walk-create-id'), { target: { value: 'imp-guest' } }) })
    await act(async () => { fireEvent.submit(rack.getByTestId('pb-walk-create-form')) })
    expect(rack.getByTestId('pb-mod-walk:imp-guest')).toBeTruthy()

    // The slot stays after the walks, for the one that reviews.
    expect(rack.getByTestId('pb-walk-blank').textContent).not.toContain('비어 있음')
    await act(async () => { fireEvent.click(rack.getByTestId('pb-walk-blank-create')) })
    await act(async () => { fireEvent.input(rack.getByTestId('pb-walk-create-id'), { target: { value: 'imp-guest-check' } }) })
    await act(async () => { fireEvent.submit(rack.getByTestId('pb-walk-create-form')) })
    expect(rack.getByTestId('pb-mod-walk:imp-guest-check')).toBeTruthy()
  })

  it('offers an operator no walk slot when there is no operator Keeper to borrow', async () => {
    const rack = await mountConnectorPatch(
      { operatorAuthority: false, walks: [], cables: [] },
      { snapshot: { walkVocabulary: { ...walkVocabulary, hostKeepers: [] } } },
    )
    expect(rack.getByTestId('pb-mode-toggle').dataset.mode).toBe('edit')
    expect(rack.queryByTestId('pb-walk-blank')).toBeNull()
  })

  it('shows a writer who is not an operator what a walk declares and offers no form', async () => {
    const rack = await mountConnectorPatch({}, { isAdmin: false, snapshot: { walkVocabulary: { ...walkVocabulary, hostKeepers: [] } } })
    await startEditing(container, 'all')

    expect(rack.getByTestId('pb-walk-card-imp-guest')).toBeTruthy()
    expect(rack.queryByTestId('pb-walk-form-imp-guest')).toBeNull()
    expect(rack.queryByTestId('pb-walk-remove-imp-guest')).toBeNull()
    await act(async () => { fireEvent.click(rack.getByTestId('pb-add-menu-btn')) })
    expect(rack.getByTestId('pb-add-gate')).toBeTruthy()
    expect(rack.queryByTestId('pb-add-walk')).toBeNull()
  })

  it('offers a writer who is not an operator no walk to add, in a patch nothing locks', async () => {
    const rack = await mountConnectorPatch(
      { operatorAuthority: false, walks: [], cables: [] },
      { isAdmin: false, snapshot: { walkVocabulary: { ...walkVocabulary, hostKeepers: [] } } },
    )
    expect(rack.getByTestId('pb-mode-toggle').dataset.mode).toBe('edit')
    expect(rack.queryByTestId('pb-walk-blank')).toBeNull()

    await act(async () => { fireEvent.click(rack.getByTestId('pb-add-menu-btn')) })
    expect(rack.getByTestId('pb-add-gate')).toBeTruthy()
    expect(rack.queryByTestId('pb-add-walk')).toBeNull()
  })
})
