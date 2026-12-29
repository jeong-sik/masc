import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import { wakeModeText, type PatchbayCable, type PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { PatchbayRack } from './patchbay-rack'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { KEEPER_CARD_TEXT, patchbayMemberLabel, type KeeperNowIndex } from './patchbay-keeper-card'
import { container, makeMockTransport, q, setUpRack, startEditing } from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('Keeper 상태 카드', () => {
  setUpRack()

  const memberEl = (key: string) => container.querySelector(`[data-testid="pb-member-${key}"]`) as HTMLButtonElement
  const cardText = (name: string) =>
    container.querySelector(`[data-testid="pb-keeper-card-${name}"]`)?.textContent ?? null
  const mountWithKeeperNow = async (keeperNow: KeeperNowIndex | null) => {
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: makeFixtureSnapshot(),
          transport: makeMockTransport([]),
          keeperNow,
        }),
        { container },
      )
    })
  }
  const click = async (el: Element) => {
    await act(async () => {
      fireEvent.click(el)
    })
  }

  it('opens under the member the person pressed, answers from the list row, and closes on a second press', async () => {
    await mountWithKeeperNow(
      new Map([
        [
          'r-1',
          {
            name: 'r-1',
            statusKind: 'running' as const,
            statusLabel: '실행 중',
            tone: 'info' as const,
            startedAtMs: null,
            whatText: 'task-42 검토 중',
            whyText: 'Patchbay: gate-to-review',
            whereText: '로컬 · reviewers',
          },
        ],
      ]),
    )
    expect(cardText('r-1')).toBeNull()
    await click(memberEl('reviewers:r-1'))
    expect(memberEl('reviewers:r-1').getAttribute('aria-expanded')).toBe('true')
    const text = cardText('r-1') ?? ''
    expect(text).toContain('task-42 검토 중')
    expect(text).toContain('Patchbay: gate-to-review')
    expect(text).toContain('로컬 · reviewers')
    // The list's why text is shown as the situation; it is not called the reason the Keeper woke.
    expect(text).not.toContain('깨운 이유')

    await click(memberEl('reviewers:r-1'))
    expect(cardText('r-1')).toBeNull()
  })

  it('shows one card at a time and closes it with Esc', async () => {
    await mountWithKeeperNow(new Map())
    await click(memberEl('reviewers:r-1'))
    await click(memberEl('builders:b-1'))
    expect(cardText('r-1')).toBeNull()
    expect(cardText('b-1')).not.toBeNull()

    await act(async () => {
      fireEvent.keyDown(window, { key: 'Escape' })
    })
    expect(cardText('b-1')).toBeNull()
  })

  it.each(['Escape', 'button'])('returns from the status card to its own Keeper via %s', async method => {
    await mountWithKeeperNow(new Map())
    const opener = memberEl('builders:b-2')
    await act(async () => { opener.focus() })
    await click(opener)
    const card = q('pb-keeper-card-b-2')!
    const close = within(card).getByRole('button', { name: 'b-2 상태 닫기' })
    await act(async () => { close.focus() })
    expect(q('pb-module-summary')).toBeNull()
    for (const marks of [{ isComposing: true }, { repeat: true }]) {
      await act(async () => { fireEvent.keyDown(close, { key: 'Escape', ...marks }) })
      expect(card.isConnected).toBe(true)
    }
    if (method === 'Escape') {
      await act(async () => { fireEvent.keyDown(close, { key: 'Escape' }) })
    } else {
      await click(close)
    }
    expect(card.isConnected).toBe(false)
    expect(document.activeElement).toBe(opener)
    expect(fireEvent.keyDown(opener, { key: 'Enter', repeat: true })).toBe(false)
    expect(opener.hasAttribute('aria-controls')).toBe(false)
  })

  it('does not take focus from another control when Esc collapses a status card', async () => {
    await mountWithKeeperNow(new Map())
    const opener = memberEl('reviewers:r-1')
    await act(async () => { opener.focus() })
    await click(opener)
    expect(document.getElementById(opener.getAttribute('aria-controls')!)).toBe(q('pb-keeper-card-r-1'))
    const other = memberEl('builders:b-1')
    await act(async () => { other.focus() })
    await act(async () => { fireEvent.keyDown(window, { key: 'Escape' }) })
    expect(cardText('r-1')).toBeNull()
    expect(document.activeElement).toBe(other)
  })

  it('closes a member’s card when the category leaves its group off the shelves, so it does not come back open', async () => {
    const pickCategory = async (id: string) => {
      if (container.querySelector(`[data-testid="pb-cat-${id}"]`) === null) {
        await click(container.querySelector('[data-testid="pb-filter-menu-btn"]')!)
      }
      await click(container.querySelector(`[data-testid="pb-cat-${id}"]`)!)
    }
    await mountWithKeeperNow(new Map())
    await click(memberEl('builders:b-1'))
    expect(cardText('b-1')).not.toBeNull()
    await pickCategory('tools')
    expect(container.querySelector('[data-testid="pb-member-builders:b-1"]')).toBeNull()
    await pickCategory('all')
    expect(memberEl('builders:b-1').getAttribute('aria-expanded')).toBe('false')
    expect(cardText('b-1')).toBeNull()
  })

  it('says it cannot tell while the list has not read its lanes', async () => {
    await mountWithKeeperNow(null)
    await click(memberEl('builders:b-2'))
    expect(cardText('b-2')).toContain(KEEPER_CARD_TEXT.unread)
  })

  it('reads a member the list holds with no card as running no turn, though the patchbay last read it busy', async () => {
    // The list shows a card for every Keeper whose turn runs; the patchbay's BUSY can be from before the turn ended.
    await mountWithKeeperNow(new Map([['b-1', null]]))
    expect(memberEl('builders:b-1').dataset.status).toBe('idle')
    await click(memberEl('builders:b-1'))
    const text = cardText('b-1') ?? ''
    expect(text).toContain(KEEPER_CARD_TEXT.quiet)
    expect(container.querySelector('[data-testid="pb-keeper-card-turn-b-1"]')).toBeNull()
  })

  it('shows the patchbay’s read for a member whose turn the list did not read, and says it cannot tell', async () => {
    await mountWithKeeperNow(new Map())
    await click(memberEl('builders:b-1'))
    expect(memberEl('builders:b-1').dataset.status).toBe('busy')
    const text = cardText('b-1') ?? ''
    expect(text).toContain(KEEPER_CARD_TEXT.untold)
    expect(text).toContain(patchbayMemberLabel('BUSY'))
  })

  it('says on the chip what the list row says, and leaves the patchbay’s older read of the turn out of the card', async () => {
    await mountWithKeeperNow(
      new Map([
        [
          'r-1',
          {
            name: 'r-1',
            statusKind: 'working' as const,
            statusLabel: '작업 진행',
            tone: 'ok' as const,
            startedAtMs: null,
            whatText: 'task-42 검토 중',
            whyText: null,
            whereText: '로컬 · reviewers',
          },
        ],
      ]),
    )
    // r-1 is IDLE in the group snapshot and the list says it has a task in progress.
    expect(memberEl('reviewers:r-1').dataset.status).toBe('idle')
    expect(memberEl('reviewers:r-1').textContent).toContain('작업 진행')
    expect(memberEl('reviewers:r-1').title).toBe('r-1 · 작업 진행 · task-42 검토 중')
    await click(memberEl('reviewers:r-1'))
    expect(cardText('r-1')).toContain('task-42 검토 중')
    expect(cardText('r-1')).not.toContain('Patchbay 표시')
    // b-1 is BUSY and the list does not hold it: the card shows the patchbay's read, and says the list does not hold it.
    await click(memberEl('builders:b-1'))
    expect(cardText('b-1')).toContain(patchbayMemberLabel('BUSY'))
    expect(cardText('b-1')).toContain(KEEPER_CARD_TEXT.untold)
  })

  it('shows a turn the list saw start as running, with its time, though the patchbay last read the member idle', async () => {
    const startedAt = Date.now() - 83_000
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: makeFixtureSnapshot(),
          transport: makeMockTransport([]),
          keeperNow: new Map([
            ['r-1', {
              name: 'r-1',
              statusKind: 'running' as const,
              statusLabel: '실행 중',
              tone: 'info' as const,
              startedAtMs: startedAt,
              whatText: '리뷰 요청을 읽는 중',
              whyText: null,
              whereText: '로컬 · reviewers',
            }],
          ]),
          turnsObservation: { observedAt: Date.now(), stale: false },
        }),
        { container },
      )
    })
    const chip = memberEl('reviewers:r-1')
    expect(chip.dataset.status).toBe('busy')
    expect(chip.querySelector('.pb-dot')?.getAttribute('data-state')).toBe('busy')
    const progress = chip.querySelector('[data-testid="pb-member-reviewers:r-1-progress"]')
    expect(progress?.textContent).toContain('실행 중')
    expect(progress?.querySelector('[role="timer"]')?.textContent).toMatch(/^1m 2\ds$/)
  })

  it('gives each Keeper the patch calls by name, in no group, a chip and a card of its own', async () => {
    const base = makeFixtureSnapshot()
    const solo: PatchbayCable = {
      id: 'to-solo',
      fromJack: 'domain:verifier.out.verdict_approved',
      toJack: 'keeper:solo.in.inbox',
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    }
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: { ...base, patches: [{ ...base.patches[0]!, cables: [...base.patches[0]!.cables, solo] }] },
          transport: makeMockTransport([]),
          keeperNow: new Map(),
        }),
        { container },
      )
    })
    const chip = container.querySelector<HTMLElement>('[data-testid="pb-direct-keeper-solo"]')!
    // The list did not read its turn and no group reads it, so the dot says nothing.
    expect(chip.dataset.status).toBe('unknown')
    expect(chip.querySelector('.pb-dot')?.hasAttribute('data-state')).toBe(false)
    await click(chip)
    expect(chip.getAttribute('aria-expanded')).toBe('true')
    const card = cardText('solo') ?? ''
    expect(card).toContain(KEEPER_CARD_TEXT.inboundKeeper)
    // The cable that ends at it is listed, with how it wakes the Keeper.
    expect(card).toContain(wakeModeText('NOW'))
    expect(card).not.toContain('Patchbay 표시')
    await click(chip)
    expect(cardText('solo')).toBeNull()
  })

  it('reads a Keeper in no group that the list holds with no card as running no turn', async () => {
    const base = makeFixtureSnapshot()
    const solo: PatchbayCable = {
      id: 'to-solo',
      fromJack: 'domain:verifier.out.verdict_approved',
      toJack: 'keeper:solo.in.inbox',
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    }
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: { ...base, patches: [{ ...base.patches[0]!, cables: [...base.patches[0]!.cables, solo] }] },
          transport: makeMockTransport([]),
          keeperNow: new Map([['solo', null]]),
        }),
        { container },
      )
    })
    const chip = container.querySelector<HTMLElement>('[data-testid="pb-direct-keeper-solo"]')!
    expect(chip.dataset.status).toBe('idle')
    expect(chip.title).toBe('solo · 실행 중인 턴 없음')
  })

  it('keeps an armed out jack when a member is pressed, because a member is not empty rack', async () => {
    await mountWithKeeperNow(new Map())
    await startEditing(container, 'all')
    const outJack = container.querySelector('button.pb-sock--out[data-readonly="false"]') as HTMLButtonElement
    expect(outJack).not.toBeNull()
    await click(outJack)
    expect(outJack.dataset.armed).toBe('true')
    expect(container.querySelector('[data-testid="patchbay-armed-strip"]')).not.toBeNull()

    await click(memberEl('builders:b-2'))
    expect(cardText('b-2')).not.toBeNull()
    expect(outJack.dataset.armed).toBe('true')
    expect(container.querySelector('[data-testid="patchbay-armed-strip"]')).not.toBeNull()
    await act(async () => { fireEvent.keyDown(memberEl('builders:b-2'), { key: 'Escape' }) })
    expect(cardText('b-2')).toBeNull()
    expect(outJack.dataset.armed).toBe('true')
  })

  it('still closes an open popover when a member is pressed', async () => {
    await mountWithKeeperNow(new Map())
    await click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    expect(container.querySelector('[data-testid="pb-preset-deck"]')).not.toBeNull()
    await click(memberEl('builders:b-2'))
    expect(container.querySelector('[data-testid="pb-preset-deck"]')).toBeNull()
    expect(cardText('b-2')).not.toBeNull()
  })

  it('closes the card when its member leaves the rack and does not reopen it when the name returns', async () => {
    const withoutR1 = (): PatchbaySnapshot => {
      const snapshot = makeFixtureSnapshot()
      return {
        ...snapshot,
        groups: snapshot.groups.map((g) =>
          g.id === 'reviewers' ? { ...g, members: g.members.filter((m) => m.name !== 'r-1') } : g),
      }
    }
    let next: () => PatchbaySnapshot = makeFixtureSnapshot
    const transport: PatchbayTransport = { ...makeMockTransport([]), loadSnapshot: vi.fn(async () => ok(next())) }
    const mount = async (refreshToken: number) => {
      await act(async () => {
        render(
          h(PatchbayRack, {
            isAdmin: true,
            canWrite: true,
            initialSnapshot: makeFixtureSnapshot(),
            transport,
            keeperNow: new Map(),
            refreshToken,
          }),
          { container },
        )
      })
    }
    await mount(0)
    await click(memberEl('reviewers:r-1'))
    expect(cardText('r-1')).not.toBeNull()

    next = withoutR1
    await mount(1)
    await waitFor(() => expect(memberEl('reviewers:r-1')).toBeNull())
    expect(cardText('r-1')).toBeNull()

    next = makeFixtureSnapshot
    await mount(2)
    await waitFor(() => expect(memberEl('reviewers:r-1')).not.toBeNull())
    expect(cardText('r-1')).toBeNull()
  })

  it('names the cables that end at the group with their wake mode and says which has never passed a signal', async () => {
    await mountWithKeeperNow(new Map())
    await click(memberEl('builders:b-1'))
    const lines = container.querySelectorAll('[data-testid="pb-keeper-card-b-1"] .pb-keeper-card-inbound li')
    // Only `reject-to-builders` ends at group:builders, and it has never fired.
    expect(lines).toHaveLength(1)
    expect(lines[0]?.textContent).toContain(KEEPER_CARD_TEXT.neverPassed)
    expect(lines[0]?.textContent).toContain('즉시 깨움')

  })
})
