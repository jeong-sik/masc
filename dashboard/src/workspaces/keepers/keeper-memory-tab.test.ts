// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest'
import {
  isKeeperMemoryFactsGqlUrl,
  isKeeperMemoryInternalsGqlUrl,
  isKeeperMemoryJournalGqlUrl,
  keeperMemoryFactsFromLegacy,
  keeperMemoryInternalsFromLegacy,
  keeperMemoryJournalFromLegacy,
} from '../../test-support/keeper-memory-graphql'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor, within } from '@testing-library/react'
import { RoutedScreen } from '../../test-support/routed-screen'
import { shellToasts } from '../../shell/shell-state'
import { KeeperMemoryTab, ORDINARY_MEMORY_LABEL, VERIFY_MEMORY_RECOVERY_LABEL } from './keeper-memory-tab'
import { absentCompaction, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('the Memory tab', () => {
  setUpKeeperScreens()

  it('tells a memory store that could not be read from one that is absent', async () => {
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (data: unknown, status = 200) =>
        new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
      if (isKeeperMemoryFactsGqlUrl(url)) {
        return json(keeperMemoryFactsFromLegacy({
          ordinary: { read_error: 'corrupted ordinary snapshot' },
          source_bound: { present: false },
          events_unreadable_lines: 0,
          events_read_error: null,
        }, 'code-reviewer-sister'))
      }
      if (isKeeperMemoryInternalsGqlUrl(url)) {
        return json(keeperMemoryInternalsFromLegacy({
          compaction: { present: true, epoch_count: 3, archived_turns_count: 45, anchor_bytes: 2048, latest_epoch_id: 3, observations_count: 12, archived_epochs_through: 2, covers_through_turn: 't45', read_error: null },
          canonical_turns: { present: true, turn_count: 60, latest_turn_id: 't60', compaction_watermark_seq: 45, compaction_watermark_epoch: 3, history_resets_count: 0, read_error: null },
          memory_digest: { present: true, revision: 9, digest_sha256: 'abc', bytes: 1024, fact_count: 12, derived_count: 2 },
          librarian_molt: { writer_kind: 'llm', writer_state: null, pending_molt: null, available_acts: ['resume'] },
        }, 'code-reviewer-sister'))
      }
      if (isKeeperMemoryJournalGqlUrl(url)) {
        return json(keeperMemoryJournalFromLegacy({ returned: 0, undecodable_lines: 0, entries: [], activity: { events: [], notes: [] } }, 'code-reviewer-sister'))
      }
      return json({})
    })
    vi.stubGlobal('fetch', mockFetch)

    const mem = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} />`)
    fireEvent.click(mem.getByRole('button', { name: '자세히 보기' }))
    await waitFor(() => {
      expect(mem.container.querySelector('[data-branch="read_error"]')?.textContent).toContain('corrupted ordinary snapshot')
      expect(mem.container.querySelector('[data-branch="absent"]')?.textContent).toContain('스냅샷 없음')
      expect(mem.container.textContent).toContain('archived 45 · observations 12 · archived through epoch 2 · covers t45')
    })
  })

  it.each([false, true])('holds the retraction until recovery, reopen = %s', async (reopen) => {
    const keeper = 'journal-replay'
    const json = (data: unknown, status = 200) =>
      new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
    let release!: () => void
    const delayed = new Promise<void>(resolve => { release = resolve })
    let revision = 4
    let writes = 0
    let reads = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeeperMemoryJournalGqlUrl(url)) return json(keeperMemoryJournalFromLegacy({ returned: 0, entries: [] }, keeper))
      if (isKeeperMemoryFactsGqlUrl(url)) {
        reads += 1
        return json(keeperMemoryFactsFromLegacy({
          ordinary: { present: true, revision, facts: revision < 5 ? [{ memory_id: 'fact-A', claim: 'Before recovery' }] : [] },
          source_bound: { present: false },
        }, keeper))
      }
      if (url.endsWith('/memory/retractions')) {
        writes += 1
        await delayed
        const body = JSON.parse(String(init?.body))
        return json({
          ok: false, code: 'memory_unwritable', keeper, plan_id: body.plan_id, stopped_at_memory_id: 'fact-A',
          retractions: [], unwritable: 'snapshot_pending', revision: 5, commit_seq: 9,
          effect_disposition: 'proven_post_effect', what_committed: 'diagnostic only',
        }, 503)
      }
      if (isKeeperMemoryInternalsGqlUrl(url)) {
        return json(keeperMemoryInternalsFromLegacy({ compaction: absentCompaction, canonical_turns: { present: false },
          memory_digest: { present: false }, librarian_molt: {} }, keeper))
      }
      return json({})
    }))
    const open = () => render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} />`)
    let view = open()
    fireEvent.click(view.getByRole('button', { name: '자세히 보기' }))
    fireEvent.click(await view.findByRole('button', { name: '철회 선택' }))
    const submit = () => view.getByRole('button', { name: 'Fact 철회' }) as HTMLButtonElement
    fireEvent.click(submit())
    await waitFor(() => expect(writes).toBe(1))
    if (reopen) {
      view.unmount()
      view = open()
      fireEvent.click(view.getByRole('button', { name: '자세히 보기' }))
      expect((await view.findByRole('button', { name: '철회 선택' }) as HTMLButtonElement).disabled).toBe(true)
      const tools = view.getByTestId('memory-tools-disclosure') as HTMLDetailsElement
      tools.open = true
      fireEvent(tools, new Event('toggle'))
    }
    release()
    const verify = await view.findByRole('button', { name: VERIFY_MEMORY_RECOVERY_LABEL }) as HTMLButtonElement
    expect(submit().disabled).toBe(true)
    expect(view.queryByText('Before recovery')).toBeNull()
    fireEvent.click(verify)
    await waitFor(() => expect(reads).toBe(reopen ? 3 : 2))
    await waitFor(() => expect(verify.disabled).toBe(false))
    expect(submit().disabled).toBe(true)
    revision = 5
    fireEvent.click(verify)
    await waitFor(() => expect(submit().disabled).toBe(false))
    expect((view.getByLabelText('철회할 memory_id') as HTMLInputElement).value).toBe('')
    expect(writes).toBe(1)
  })

  it('keeps Keeper facts visible when Journal fails and reports an already absent fact as such', async () => {
    const keeper = 'code-reviewer-sister'
    const json = (data: unknown, status = 200) =>
      new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
    let resolveJournal!: (response: Response) => void
    let resolveRetraction!: (response: Response) => void
    const firstJournal = new Promise<Response>(resolve => { resolveJournal = resolve })
    const retraction = new Promise<Response>(resolve => { resolveRetraction = resolve })
    let journalReads = 0
    let factReads = 0
    const retractions: { plan_id: string; retractions: unknown }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeeperMemoryJournalGqlUrl(url)) {
        if (++journalReads === 1) return firstJournal
        return json(keeperMemoryJournalFromLegacy({ returned: 0, entries: [] }, keeper))
      }
      if (isKeeperMemoryFactsGqlUrl(url)) {
        ++factReads
        return json(keeperMemoryFactsFromLegacy({
          ordinary: { present: true, revision: 5, facts: [{ memory_id: 'fact-A', claim: 'Keeper fact body' }] },
          source_bound: { present: false },
        }, keeper))
      }
      if (url.endsWith('/memory/retractions')) {
        retractions.push(JSON.parse(String(init?.body)))
        return retraction
      }
      if (isKeeperMemoryInternalsGqlUrl(url)) {
        return json(keeperMemoryInternalsFromLegacy({ compaction: absentCompaction, canonical_turns: { present: false },
          memory_digest: { present: false }, librarian_molt: {} }, keeper))
      }
      return json({})
    }))
    const view = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} />`)
    fireEvent.click(view.getByRole('button', { name: '자세히 보기' }))
    const facts = within(await view.findByRole('region', { name: ORDINARY_MEMORY_LABEL }))
    await facts.findByText('Keeper fact body')
    expect(view.getByRole('heading', { name: '기억 저널 (—)' })).toBeTruthy()
    expect(view.queryByText('메모리 저널 기록 없음')).toBeNull()
    await act(async () => { resolveJournal(json({ error: 'Journal unavailable' }, 503)) })
    expect((await view.findByRole('alert')).textContent).toContain('Journal unavailable')
    expect(facts.getByText('Keeper fact body')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '메모리 저널 다시 불러오기' }))
    await view.findByRole('heading', { name: '기억 저널 (0)' })
    expect(factReads).toBe(1)

    fireEvent.click(view.getByRole('button', { name: '철회 선택' }))
    fireEvent.click(view.getByRole('button', { name: 'Fact 철회' }))
    expect((view.getByRole('button', { name: '철회 요청 중…' }) as HTMLButtonElement).disabled).toBe(true)
    expect(retractions[0]?.retractions).toEqual([{ memory_id: 'fact-A', reason: 'operator_cleanup' }])
    await act(async () => {
      resolveRetraction(json({
        ok: true, keeper, plan_id: retractions[0]?.plan_id,
        retractions: [{ memory_id: 'fact-A', outcome: 'not_current' }],
      }))
    })
    await waitFor(() =>
      expect(shellToasts.value.some((t) => t.tone === 'info' && t.message === '현재 메모리에 없는 항목 · fact-A')).toBe(true),
    )
    expect(shellToasts.value.some((t) => t.message === '철회 완료 · fact-A')).toBe(false)
  })

  it('says which memory reads failed and what each journal entry changed', async () => {
    const journalEntries = Array.from({ length: 15 }, (_, i) => ({
      structural_id: `j-${i}`,
      ok: true,
      revision: i + 1,
      source: { kind: 'librarian' },
      change: {
        added: [{ memory_id: `sha256:${'a'.repeat(64)}`, category: 'lesson' }, { memory_id: `sha256:${'b'.repeat(64)}`, category: 'lesson' }],
        removed: [{ memory_id: `sha256:${'c'.repeat(64)}`, category: 'lesson' }],
        retained: i,
        invalidated: [{ missing_premise_ids: [`sha256:${'d'.repeat(64)}`] }],
      },
    }))
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (isKeeperMemoryFactsGqlUrl(url)) {
        return json(keeperMemoryFactsFromLegacy({
          ordinary: { present: false },
          source_bound: { present: false },
          events_unreadable_lines: 3,
          events_read_error: 'permission denied on events.jsonl',
        }, 'code-reviewer-sister'))
      }
      if (isKeeperMemoryInternalsGqlUrl(url)) {
        return json(keeperMemoryInternalsFromLegacy({
          compaction: { ...absentCompaction, read_error: 'compaction crc mismatch' },
          canonical_turns: { present: false, turn_count: 0, latest_turn_id: null, compaction_watermark_seq: null, compaction_watermark_epoch: null, history_resets_count: 0, read_error: 'canonical log truncated' },
          memory_digest: { present: true, revision: 4, digest_sha256: 'abc', bytes: 120, fact_count: 2, derived_count: 1 },
          librarian_molt: { writer_kind: 'in_process', writer_state: 'stopped', pending_molt: { kind: 'compaction' }, available_acts: ['resume'] },
        }, 'code-reviewer-sister'))
      }
      if (isKeeperMemoryJournalGqlUrl(url)) {
        return json(keeperMemoryJournalFromLegacy({
          returned: 15,
          undecodable_lines: 0,
          entries: journalEntries,
          activity: { events: [], notes: [] },
        }, 'code-reviewer-sister'))
      }
      return json({})
    })

    const mem = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} />`)
    fireEvent.click(mem.getByRole('button', { name: '자세히 보기' }))
    await waitFor(() => {
      expect(mem.container.textContent).toContain('permission denied on events.jsonl')
      expect(mem.container.textContent).toContain('compaction crc mismatch')
      expect(mem.container.textContent).toContain('canonical log truncated')
      expect(mem.container.textContent).toContain('in_process · stopped')
      expect(mem.container.textContent).toContain('대기 molt: kind=compaction')
      expect(mem.container.textContent).toContain('상위 12건 표시 (전체 15건)')
      expect(mem.container.textContent).toContain('+2 / -1')
      expect(mem.container.textContent).toContain('invalidated 1')
    })
  })
})
