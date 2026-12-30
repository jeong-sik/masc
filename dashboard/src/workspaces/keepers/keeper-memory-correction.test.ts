// @vitest-environment jsdom

import { createHash, webcrypto } from 'node:crypto'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { makeSignedInSession, withWorkspaceRead } from '../../test-support/auth-session'
import {
  isKeeperMemoryFactsGqlUrl,
  isKeeperMemoryInternalsGqlUrl,
  isKeeperMemoryJournalGqlUrl,
  keeperMemoryFactsFromLegacy,
  keeperMemoryInternalsFromLegacy,
  keeperMemoryJournalFromLegacy,
} from '../../test-support/keeper-memory-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { postKeeperMemoryCorrection, postKeeperMemoryRetractions } from './keeper-memory-actions-api'
import { KeeperMemoryTab, ORDINARY_MEMORY_LABEL, VERIFY_MEMORY_RECOVERY_LABEL } from './keeper-memory-tab'
import { requireRecovery } from './keeper-retraction-recovery'

const memoryIdOf = (text: string) => 'sha256:' + createHash('sha256').update(text, 'utf8').digest('hex')
const KEEPER = 'sample-keeper'
const digest = (hex: string) => `sha256:${hex.repeat(64)}`

interface Correction { readonly plan_id: string; readonly memory_id: string; readonly claim: string }
/** What the server holds. A test moves it on when its server commits. */
interface Memory { revision: number; facts: readonly unknown[] }

const fact = (hex: string, claim: string, basis?: unknown) => ({
  memory_id: digest(hex), claim, category: 'lesson', first_seen: 100, last_seen: 300, basis,
})

/** One derivation for each list of premises. */
const drawnFrom = (...derivations: string[][]) => ({
  kind: 'derived',
  derivations: derivations.map((premises, index) => ({ rule_id: `rule-${index}`, premise_ids: premises.map(digest) })),
})

const json = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })

const corrected = ({ plan_id, memory_id, claim }: Correction) => json({
  ok: true, keeper: KEEPER, plan_id, memory_id, corrected_memory_id: memoryIdOf(claim), outcome: 'corrected',
  revision: 8, removed_memory_ids: [memory_id], support_invalidations: [],
})

/** Returns the corrections the page sent. `answer` is told how many that makes. */
function serve(
  memory: Memory,
  answer: (correction: Correction, count: number) => Response | Promise<Response>,
  captures: unknown = {},
) {
  const sent: Correction[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (url.endsWith(`/keepers/${KEEPER}/memory/corrections`)) {
      const correction = JSON.parse(String(init?.body)) as Correction
      sent.push(correction)
      return answer(correction, sent.length)
    }
    if (isKeeperMemoryFactsGqlUrl(url)) {
      return json(keeperMemoryFactsFromLegacy({
        ordinary: { present: true, revision: memory.revision, facts: memory.facts }, source_bound: { present: false },
      }, KEEPER))
    }
    if (isKeeperMemoryJournalGqlUrl(url)) return json(keeperMemoryJournalFromLegacy({ returned: 0, entries: [] }, KEEPER))
    if (isKeeperMemoryInternalsGqlUrl(url)) return json(keeperMemoryInternalsFromLegacy({}, KEEPER))
    if (url.includes('/prompt-captures')) return json(captures)
    return json({})
  }))
  return sent
}

const openTab = () =>
  render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName=${KEEPER} ownership=${{ kind: 'operator' }} />`)

async function openForm(claim: string) {
  const view = openTab()
  fireEvent.click(view.getByRole('button', { name: '자세히 보기' }))
  const table = within(await view.findByRole('region', { name: ORDINARY_MEMORY_LABEL }))
  const correct = async (held: string) => {
    const row = (await table.findByText(held)).closest('tr')
    fireEvent.click(within(row!).getByRole('button', { name: '고치기' }))
  }
  await correct(claim)
  const form = () => within(view.getByRole('dialog', { name: '기억 고치기' }))
  const field = () => form().getByLabelText('기억 내용') as HTMLTextAreaElement
  return {
    view,
    table,
    correct,
    form,
    field,
    type: (text: string) => { fireEvent.input(field(), { target: { value: text } }) },
    button: (name: string | RegExp) => form().getByRole('button', { name }) as HTMLButtonElement,
    closed: () => waitFor(() => expect(view.queryByRole('dialog')).toBeNull()),
  }
}

beforeEach(() => {
  vi.stubGlobal('crypto', webcrypto)
  resetAuthStateForTests()
  resourceCache.clearAll()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  vi.useRealTimers()
  cleanup()
  // A write in flight and a pending recovery belong to the session.
  bumpSessionEpoch()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('correcting a memory', () => {
  it('sends the typed text once, closes and shows what Memory holds now', async () => {
    const memory: Memory = { revision: 7, facts: [fact('a', 'The key is in the vault.')] }
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    const sent = serve(memory, async (correction) => {
      await held
      memory.revision = 8
      memory.facts = [{ ...fact('b', correction.claim), memory_id: memoryIdOf(correction.claim) }]
      return corrected(correction)
    })
    const page = await openForm('The key is in the vault.')
    expect(page.field().value).toBe('The key is in the vault.')
    expect(page.button('저장').disabled).toBe(true)

    page.type('  The key is in the team vault.\n')
    const save = page.button('저장')
    await act(async () => { save.click(); save.click() })
    await waitFor(() => expect(sent).toHaveLength(1))
    release()

    await page.closed()
    await page.table.findByText('The key is in the team vault.')
    expect(page.table.queryByText('The key is in the vault.')).toBeNull()
    expect(sent).toEqual([
      { plan_id: expect.any(String), memory_id: digest('a'), claim: 'The key is in the team vault.' },
    ])
  })

  it('opens on the memory that is being read', async () => {
    const entry = {
      turn_ref: 'run#3', trace_id: 'run', absolute_turn: 3, captured_at: 100, ordinary_memory_ids: [digest('b')],
      block_count: 0, total_block_bytes: 0, assembled_bytes: 0, has_assembled: false,
      has_system_prompt: false, system_prompt_bytes: 0, blocks: [],
    }
    serve(
      { revision: 7, facts: [fact('a', 'Not in that turn.'), fact('b', 'Read in turn 3.')] },
      corrected,
      { schema: 'masc.prompt-capture-index.v1', keeper: KEEPER, count: 1, skipped_rows: 0, entries: [entry] },
    )
    const view = openTab()
    const reader = within(view.getByRole('region', { name: '기억과 대화' }))
    fireEvent.click(await reader.findByRole('button', { name: '고치기' }))
    const field = within(view.getByRole('dialog', { name: '기억 고치기' })).getByLabelText('기억 내용')
    expect((field as HTMLTextAreaElement).value).toBe('Read in turn 3.')
  })

  it('names the memories that leave with the old text, and no other', async () => {
    serve({
      revision: 7,
      facts: [
        fact('a', 'Builds run on the old host.'),
        fact('b', 'Caches live on the old host.', drawnFrom(['a'])),
        fact('c', 'Cache cleanup runs there.', drawnFrom(['b'])),
        fact('d', 'Builds are slow on Mondays.', drawnFrom(['a'], ['e'])),
        fact('e', 'Monday builds were timed.'),
      ],
    }, corrected)
    const page = await openForm('Builds run on the old host.')
    expect(page.form().getAllByRole('listitem').map((item) => item.textContent).sort())
      .toEqual(['Cache cleanup runs there.', 'Caches live on the old host.'])
  })

  it('preserves the submitted text when another claim is acknowledged under the same plan', async () => {
    const sent = serve({ revision: 7, facts: [fact('a', 'Original')] }, (request) =>
      corrected({ ...request, claim: 'Older submission' }))
    const page = await openForm('Original')
    page.type('새로 고친 기억 ✅')
    fireEvent.click(page.button('저장'))
    await page.form().findByRole('alert')
    expect(page.field().value).toBe('새로 고친 기억 ✅')
    expect(sent).toHaveLength(1)
  })

  it('repeats the same request after a lost answer', async () => {
    const memory: Memory = { revision: 7, facts: [fact('a', 'The key is in the vault.')] }
    const sent = serve(memory, (correction, count) => {
      if (count === 1) {
        memory.revision = 8
        memory.facts = [{ ...fact('b', correction.claim), memory_id: memoryIdOf(correction.claim) }]
        throw new TypeError('connection reset')
      }
      const { plan_id, memory_id } = correction
      return json({
        ok: true, keeper: KEEPER, plan_id, memory_id, corrected_memory_id: memoryIdOf(correction.claim), outcome: 'already_corrected',
      })
    })
    const page = await openForm('The key is in the vault.')
    page.type('The key is in the team vault.')
    fireEvent.click(page.button('저장'))
    await page.form().findByRole('alert')
    expect(page.field().value).toBe('The key is in the team vault.')

    fireEvent.click(page.button('저장'))
    await page.closed()
    expect(sent).toHaveLength(2)
    expect(sent[1]).toEqual(sent[0])
  })

  it('sends nothing more until the recovery of a committed correction was read', async () => {
    const memory: Memory = { revision: 7, facts: [fact('a', 'The key is in the vault.')] }
    const sent = serve(memory, ({ plan_id, memory_id }) => json({
      ok: false, code: 'memory_unwritable', unwritable: 'snapshot_pending', keeper: KEEPER, plan_id, memory_id,
      effect_disposition: 'proven_post_effect', what_committed: 'diagnostic only', commit_seq: 9, revision: 8,
    }, 503))
    const page = await openForm('The key is in the vault.')
    page.type('The key is in the team vault.')
    fireEvent.click(page.button('저장'))
    await page.form().findByRole('alert')
    expect(page.field().value).toBe('The key is in the team vault.')
    expect(page.button('저장').disabled).toBe(true)
    await page.view.findByRole('button', { name: VERIFY_MEMORY_RECOVERY_LABEL })

    fireEvent.click(page.button('그만두기'))
    fireEvent.click(page.view.getByRole('button', { name: '기억 읽기로' }))
    const verify = page.view.getByRole('button', { name: VERIFY_MEMORY_RECOVERY_LABEL })
    expect(page.view.queryByRole('button', { name: 'The key is in the vault.' })).toBeNull()

    memory.revision = 8
    memory.facts = [fact('b', 'The key is in the team vault.')]
    fireEvent.click(verify)
    await page.view.findByRole('button', { name: 'The key is in the team vault.' })
    expect(page.view.queryByRole('button', { name: VERIFY_MEMORY_RECOVERY_LABEL })).toBeNull()
    expect(sent).toHaveLength(1)
  })

  it('says why it cannot save when a retraction sent earlier needs recovery', async () => {
    const sent = serve({ revision: 7, facts: [fact('a', 'The key is in the vault.')] }, corrected)
    const page = await openForm('The key is in the vault.')
    page.type('The key is in the team vault.')
    expect(page.form().queryByRole('alert')).toBeNull()

    act(() => { requireRecovery(KEEPER, { kind: 'append_unconfirmed' }) })
    await page.form().findByRole('alert')
    fireEvent.click(page.button('저장'))
    expect(page.field().value).toBe('The key is in the team vault.')
    expect(sent).toHaveLength(0)
  })

  it('keeps the typed text and stops when the memory changed meanwhile', async () => {
    const memory: Memory = { revision: 7, facts: [fact('a', 'The key is in the vault.')] }
    serve(memory, () => {
      memory.revision = 8
      memory.facts = [fact('c', 'The key was rotated.')]
      return json({ error: 'memory is not current', code: 'memory_fact_not_current' }, 409)
    })
    const page = await openForm('The key is in the vault.')
    page.type('The key is in the team vault.')
    fireEvent.click(page.button('저장'))
    await page.form().findByRole('alert')
    await page.table.findByText('The key was rotated.')
    expect(page.field().value).toBe('The key is in the team vault.')
    expect(page.button('저장').disabled).toBe(true)
  })

  it('saves another text after a refused one', async () => {
    const memory: Memory = { revision: 7, facts: [fact('a', 'Builds run on the old host.')] }
    const sent = serve(memory, (correction, count) => count === 1
      ? json({ error: 'claim is the text of a memory that rests on this one', code: 'memory_claim_rests_on_fact' }, 409)
      : corrected(correction))
    const page = await openForm('Builds run on the old host.')
    page.type('Caches live on the old host.')
    fireEvent.click(page.button('저장'))
    await page.form().findByRole('alert')
    page.type('Builds run on the new host.')
    fireEvent.click(page.button('저장'))
    await page.closed()
    expect(sent.map(({ claim }) => claim)).toEqual(['Caches live on the old host.', 'Builds run on the new host.'])
  })

  it('keeps the draft open during a save and after a refusal', async () => {
    const memory: Memory = { revision: 7, facts: [fact('a', 'The key is in the vault.')] }
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    const sent = serve(memory, async () => {
      await held
      return json({ error: 'the snapshot could not be read', code: 'snapshot_unreadable' }, 503)
    })
    const page = await openForm('The key is in the vault.')
    page.type('The key is in the team vault.')
    fireEvent.click(page.button('저장'))
    await waitFor(() => expect(sent).toHaveLength(1))
    expect(page.button('그만두기').disabled).toBe(true)
    page.button('그만두기').click()
    fireEvent.keyDown(page.field(), { key: 'Escape' })
    expect(page.field().value).toBe('The key is in the team vault.')
    release()

    await page.form().findByRole('alert')
    expect(page.field().value).toBe('The key is in the team vault.')
    expect(page.button('그만두기').disabled).toBe(false)
  })

  it('closes on Escape only while nothing was typed', async () => {
    serve({ revision: 7, facts: [fact('a', 'The key is in the vault.')] }, corrected)
    const page = await openForm('The key is in the vault.')
    page.type('The key is')
    fireEvent.keyDown(page.field(), { key: 'Escape' })
    expect(page.field().value).toBe('The key is')
    page.type('The key is in the vault.')
    fireEvent.keyDown(page.field(), { key: 'Escape' })
    await page.closed()
  })

  it('sets aria-invalid only on invalid-input refusals and clears on edit, while keeping aria-describedby for operational/server refusals', async () => {
    const memory: Memory = { revision: 7, facts: [fact('a', 'The key is in the vault.')] }
    let mode:
      | 'unanswered'
      | 'not_current'
      | 'keeper_not_registered'
      | 'forbidden'
      | 'snapshot_unreadable'
      | 'rate_limited'
      | 'invalid_keeper_name'
      | 'rests_on_fact'
      | 'invalid_request' = 'unanswered'
    serve(memory, ({ plan_id, memory_id }) => {
      switch (mode) {
        case 'unanswered': throw new TypeError('connection reset')
        case 'not_current': return json({ error: 'memory is not current', code: 'memory_fact_not_current' }, 409)
        case 'keeper_not_registered':
          return json({
            ok: false, code: 'memory_unwritable', unwritable: 'keeper_not_registered',
            keeper: KEEPER, plan_id, memory_id,
          }, 503)
        case 'forbidden': return json({ error: 'admin required' }, 403)
        case 'snapshot_unreadable': return json({ error: 'the snapshot could not be read', code: 'snapshot_unreadable' }, 503)
        case 'rate_limited': return json({ error: 'too many requests', code: 'rate_limited' }, 429)
        case 'invalid_keeper_name': return json({ error: 'invalid keeper name', code: 'invalid_keeper_name' }, 400)
        case 'rests_on_fact': return json({ error: 'claim rests on fact', code: 'memory_claim_rests_on_fact' }, 409)
        case 'invalid_request': return json({ error: 'claim is rejected', code: 'invalid_request' }, 400)
      }
    })

    // Non-input errors keep aria-describedby alert without marking the textarea aria-invalid or clearing on edit
    for (const nonInputMode of [
      'unanswered', 'not_current', 'keeper_not_registered', 'forbidden', 'snapshot_unreadable',
      'rate_limited', 'invalid_keeper_name',
    ] as const) {
      mode = nonInputMode
      const page = await openForm('The key is in the vault.')
      page.type(`Draft for ${nonInputMode}.`)
      fireEvent.click(page.button('저장'))
      const alert = await page.form().findByRole('alert')
      expect(page.field().getAttribute('aria-invalid')).toBeNull()
      expect(page.field().getAttribute('aria-describedby')?.split(/\s+/)).toContain(alert.id)

      if (nonInputMode === 'rate_limited' || nonInputMode === 'invalid_keeper_name') {
        page.type(`Edited after ${nonInputMode}.`)
        expect(page.field().getAttribute('aria-invalid')).toBeNull()
        expect(page.form().getByRole('alert').id).toBe(alert.id)
      }

      fireEvent.click(page.button('그만두기'))
      await page.closed()
      cleanup()
    }

    // Invalid-input refusals (memory_claim_rests_on_fact & 400 validation) set aria-invalid="true" and clear on edit
    for (const inputMode of ['rests_on_fact', 'invalid_request'] as const) {
      mode = inputMode
      const page = await openForm('The key is in the vault.')
      page.type(`Bad text for ${inputMode}.`)
      fireEvent.click(page.button('저장'))
      const alert = await page.form().findByRole('alert')
      expect(page.field().getAttribute('aria-invalid')).toBe('true')
      expect(page.field().getAttribute('aria-describedby')?.split(/\s+/)).toContain(alert.id)

      page.type(`Better text for ${inputMode}.`)
      expect(page.field().getAttribute('aria-invalid')).toBeNull()
      expect(page.form().queryByRole('alert')).toBeNull()
      fireEvent.click(page.button('그만두기'))
      await page.closed()
      cleanup()
    }
  })
})

describe('the answer to a correction', () => {
  const ask = (response: Response | Promise<Response>) => {
    vi.stubGlobal('fetch', withWorkspaceRead(authSession.peek(), async () => response))
    return postKeeperMemoryCorrection(KEEPER, { plan_id: 'plan', memory_id: digest('a'), claim: 'A new text.' })
  }

  it('preserves each confirmed edit and reads summary presence only from its own receipt', async () => {
    for (const retained of [true, false, undefined, 'unknown']) {
      const observed = typeof retained === 'boolean' ? retained : null
      const answer = await ask(json({
        ok: true, keeper: KEEPER, plan_id: 'plan', memory_id: digest('a'), corrected_memory_id: memoryIdOf('A new text.'),
        outcome: 'corrected', working_state_retained: retained, revision: 8, removed_memory_ids: [digest('c'), digest('a')],
        support_invalidations: [{ memory_id: digest('c'), missing_premise_ids: [digest('a')] }],
      }))
      expect(answer).toEqual({ kind: 'corrected', lostSupport: 1, workingStateRetained: observed })
    }
    const retractions = ['a', 'b', 'c'].map(hex => ({ memory_id: digest(hex), reason: 'source changed' }))
    const reply = json({
      ok: true, keeper: KEEPER, plan_id: 'batch',
      retractions: [
        { memory_id: digest('a'), outcome: 'retracted', working_state_retained: true, revision: 8, removed_memory_ids: [digest('a')], support_invalidations: [] },
        { memory_id: digest('b'), outcome: 'not_current' },
        { memory_id: digest('c'), outcome: 'retracted', working_state_retained: false, revision: 9, removed_memory_ids: [digest('c')], support_invalidations: [] },
      ],
    })
    vi.stubGlobal('fetch', withWorkspaceRead(authSession.peek(), async () => reply))
    const result = await postKeeperMemoryRetractions(KEEPER, retractions, 'batch')
    expect(result.ok && result.value).toEqual([
      { memoryId: digest('a'), outcome: 'retracted', workingStateRetained: true },
      { memoryId: digest('b'), outcome: 'not_current' },
      { memoryId: digest('c'), outcome: 'retracted', workingStateRetained: false },
    ])
  })

  it('requires the exact UTF-8 claim and a complete set of removals', async () => {
    const id = digest('a')
    const claim = 'A new text.'
    const identity = { ok: true, keeper: KEEPER, plan_id: 'plan', memory_id: id, corrected_memory_id: memoryIdOf(claim) }
    const loss = { memory_id: digest('c'), missing_premise_ids: [id] }
    const receipt = { ...identity, outcome: 'corrected', revision: 8, removed_memory_ids: [id], support_invalidations: [] }
    expect(await ask(json({ ...identity, outcome: 'already_corrected' }))).toEqual({ kind: 'already_corrected' })
    for (const malformed of [
      { corrected_memory_id: memoryIdOf('A new text') }, { corrected_memory_id: undefined },
      { revision: 0 }, { revision: 1.5 }, { removed_memory_ids: [] }, { removed_memory_ids: [id, id] },
      { removed_memory_ids: [digest('c')] }, { removed_memory_ids: [id, digest('c')] },
      { support_invalidations: [loss] }, { removed_memory_ids: [id, digest('c')], support_invalidations: [loss, loss] },
      { removed_memory_ids: [id, digest('c')], support_invalidations: [{ ...loss, missing_premise_ids: [] }] },
      { removed_memory_ids: [id, identity.corrected_memory_id], support_invalidations: [{ ...loss, memory_id: identity.corrected_memory_id }] },
      { outcome: 'already_corrected' }, { error: 'not written' },
    ]) expect(await ask(json({ ...receipt, ...malformed }))).toEqual({ kind: 'unanswered' })
    expect(await ask(json(receipt, 202))).toEqual({ kind: 'unanswered' })
    expect(await ask(json({ ...identity, outcome: 'already_corrected', corrected_memory_id: digest('c') })))
      .toEqual({ kind: 'unanswered' })
    const unicode = '다음 차례는 민지입니다. 🗓'
    vi.stubGlobal('fetch', withWorkspaceRead(authSession.peek(), async () =>
      json({ ...receipt, corrected_memory_id: memoryIdOf(unicode) })))
    expect(await postKeeperMemoryCorrection(KEEPER, { plan_id: 'plan', memory_id: id, claim: unicode }))
      .toEqual({ kind: 'corrected', lostSupport: 0, workingStateRetained: null })
  })

  it('sends nothing if claim identity cannot be computed or the session changes during the digest', async () => {
    const request = { plan_id: 'plan', memory_id: digest('a'), claim: 'Changed' }
    const fetch = vi.fn<typeof globalThis.fetch>()
    vi.stubGlobal('fetch', fetch)
    vi.stubGlobal('crypto', { getRandomValues: webcrypto.getRandomValues.bind(webcrypto) })
    expect((await postKeeperMemoryCorrection(KEEPER, request)).kind).toBe('refused')
    vi.stubGlobal('crypto', webcrypto)
    const answer = postKeeperMemoryCorrection(KEEPER, request)
    bumpSessionEpoch()
    expect((await answer).kind).toBe('unanswered')
    expect(fetch).not.toHaveBeenCalled()
  })

  it('never infers a definite refusal from an unknown writer or a mismatched error receipt', async () => {
    const body = { ok: false, keeper: KEEPER, plan_id: 'plan', memory_id: digest('a'),
      code: 'memory_unwritable', unwritable: 'keeper_not_registered' }
    for (const bad of [
      { ...body, unwritable: 'store_stopped' }, { ...body, plan_id: 'another' },
      { ...body, memory_id: digest('c') }, { ...body, ok: true }, { ...body, code: 'gateway' },
      { ...body, code: 'memory_fact_not_current' }, { ...body, effect_disposition: 'proven_post_effect' },
    ]) expect(await ask(json(bad, 503))).toEqual({ kind: 'unanswered' })
  })

  it('does not confirm an absent or repeated removal and checks per-row outcomes', async () => {
    const id = digest('a')
    const request = [{ memory_id: id, reason: 'no longer valid' }]
    const retraction = { outcome: 'retracted', memory_id: id, revision: 8, removed_memory_ids: [id], support_invalidations: [] }
    for (const row of [
      { ...retraction, removed_memory_ids: [digest('b')] }, { ...retraction, removed_memory_ids: [id, id] },
      { ...retraction, revision: -1 }, { ...retraction, outcome: 'not_current' }, { ...retraction, support_invalidations: [{}] },
    ]) {
      vi.stubGlobal('fetch', withWorkspaceRead(authSession.peek(), async () =>
        json({ ok: true, keeper: KEEPER, plan_id: 'plan', retractions: [row] })))
      const result = await postKeeperMemoryRetractions(KEEPER, request, 'plan')
      expect(result).toMatchObject({ ok: false, error: { kind: 'decode' } })
    }
  })

  it('stays open when nothing says what became of the write', async () => {
    for (const response of [
      new Response('Internal Server Error', { status: 500 }),
      json({ ok: true, keeper: 'another-keeper' }),
      json({
        ok: false, code: 'memory_unwritable', unwritable: 'snapshot_pending', effect_disposition: 'proven_post_effect',
      }, 503),
    ]) expect(await ask(response)).toEqual({ kind: 'unanswered' })
  })

  it('stays open when the server does not answer in time', async () => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    let sending!: () => void
    const started = new Promise<void>(resolve => { sending = resolve })
    vi.stubGlobal('fetch', withWorkspaceRead(authSession.peek(), async () => {
      sending()
      return new Promise<Response>(() => {})
    }))
    const answer = postKeeperMemoryCorrection(KEEPER, { plan_id: 'plan', memory_id: digest('a'), claim: 'A new text.' })
    await started
    await vi.advanceTimersByTimeAsync(DEFAULT_POST_TIMEOUT_MS)
    expect(await answer).toEqual({ kind: 'unanswered' })
  })

  it('is a refusal when the server says why it wrote nothing, distinguishing input validation from operational refusals', async () => {
    for (const [response, invalidInput] of [
      [json({
        ok: false, code: 'memory_unwritable', unwritable: 'keeper_not_registered',
        keeper: KEEPER, plan_id: 'plan', memory_id: digest('a'),
      }, 503), false],
      [json({ error: 'the snapshot could not be read', code: 'snapshot_unreadable' }, 503), false],
      [json({ error: 'forbidden' }, 403), false],
      [json({ error: 'too many requests', code: 'rate_limited' }, 429), false],
      [json({ error: 'invalid keeper name', code: 'invalid_keeper_name' }, 400), false],
      [json({ error: 'claim is the text this memory already has', code: 'invalid_request' }, 400), true],
      [json({ error: 'claim rests on fact', code: 'memory_claim_rests_on_fact' }, 409), true],
    ] as const) {
      const answer = await ask(response)
      expect(answer.kind).toBe('refused')
      if (answer.kind === 'refused') expect(answer.invalidInput).toBe(invalidInput)
    }
  })
})
