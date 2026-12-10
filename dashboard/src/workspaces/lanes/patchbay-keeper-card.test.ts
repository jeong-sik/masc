// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render } from '@testing-library/react'
import { h } from '../../lib/html'
import type { SpotlightActor } from './lanes-model'
import {
  KEEPER_CARD_TEXT,
  KeeperNowCard,
  keeperCardFacts,
  keeperNowIndex,
  turnReadNames,
  turnText,
  wakeModeText,
} from './patchbay-keeper-card'

function actor(overrides: Partial<SpotlightActor> & Pick<SpotlightActor, 'name' | 'laneId'>): SpotlightActor {
  return {
    key: `${overrides.laneId}::${overrides.name}`,
    actorKind: 'keeper',
    laneTitle: `흐름 ${overrides.laneId}`,
    group: null,
    statusKind: 'running',
    faultState: 'none',
    statusLabel: '실행 중',
    tone: 'info',
    activity: 'turning',
    startedAtMs: null,
    whereText: '로컬',
    runtimeText: null,
    whatText: '리뷰 요청을 읽는 중',
    taskSummaryText: null,
    whyText: null,
    faultText: null,
    activeTaskCount: 0,
    awaitingVerificationCount: 0,
    queuedHoldingCount: 0,
    ...overrides,
  }
}

describe('turnReadNames', () => {
  it('keeps only Keepers whose turn the turns read answered, so a Keeper the viewer may not read is not called idle', () => {
    const turns = new Map([
      ['ada', { status: 'ok' as const }],
      ['bo', { status: 'unavailable' as const }],
    ])
    expect(turnReadNames(['ada', 'bo', 'cy'], turns)).toEqual(['ada'])
  })
})

describe('keeperNowIndex', () => {
  it('groups rows by Keeper name, keeps the list order, and holds every listed Keeper', () => {
    const index = keeperNowIndex(
      [
        actor({ name: 'ada', laneId: 'l1', whatText: 'a-1' }),
        actor({ name: 'bob', laneId: 'l1', whatText: 'b-1' }),
        actor({ name: 'ada', laneId: 'l2', whatText: 'a-2' }),
      ],
      ['ada', 'bob', 'cy'],
    )
    expect(index.get('ada')?.map((row) => row.whatText)).toEqual(['a-1', 'a-2'])
    expect(index.get('bob')?.map((row) => row.whatText)).toEqual(['b-1'])
    expect(index.get('cy')).toEqual([])
    expect(index.get('zed')).toBeUndefined()
  })
})

describe('keeperCardFacts', () => {
  const index = keeperNowIndex([actor({ name: 'ada', laneId: 'l1' })], ['ada', 'cy'])

  it('says it cannot tell while the list is not read whole', () => {
    expect(keeperCardFacts('ada', null)).toEqual({ kind: 'unread' })
    expect(keeperCardFacts('ada', undefined)).toEqual({ kind: 'unread' })
  })

  it('says the Keeper runs no turn when the list holds it with no row', () => {
    expect(keeperCardFacts('cy', index)).toEqual({ kind: 'quiet' })
  })

  it('says the list does not hold a Keeper it was not given', () => {
    expect(keeperCardFacts('zed', index)).toEqual({ kind: 'untold' })
  })

  it('hands over the rows of a Keeper the list does hold', () => {
    const facts = keeperCardFacts('ada', index)
    expect(facts.kind).toBe('rows')
  })
})

describe('KeeperNowCard', () => {
  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
  })

  const renderCard = (props: Partial<Parameters<typeof KeeperNowCard>[0]> = {}) => {
    const facts = keeperCardFacts('ada', keeperNowIndex([
      actor({
        name: 'ada',
        laneId: 'l1',
        whatText: 'T-12 · 로그인 오류 고치기',
        whyText: 'Patchbay: review-loop',
        whereText: 'mac-studio · reviewers',
        statusLabel: '실행 중',
      }),
    ], ['ada']))
    return render(
      h(KeeperNowCard, {
        name: 'ada',
        facts,
        turn: 'IDLE',
        inboundTo: 'group',
        inbound: { kind: 'patch', enabled: true, lines: [] },
        onClose: () => undefined,
        ...props,
      }),
    )
  }

  it('answers what, why and where from the list row', () => {
    const { container } = renderCard()
    const text = container.textContent ?? ''
    expect(text).toContain('T-12 · 로그인 오류 고치기')
    expect(text).toContain('Patchbay: review-loop')
    expect(text).not.toContain('깨운 이유')
    expect(text).toContain('mac-studio · reviewers')
    expect(text).toContain('실행 중')
  })

  it('says no reason is recorded instead of leaving the line empty', () => {
    const facts = keeperCardFacts('ada', keeperNowIndex([actor({ name: 'ada', laneId: 'l1', whyText: null })], ['ada']))
    const { container } = renderCard({ facts })
    expect(container.textContent).toContain(KEEPER_CARD_TEXT.noContext)
  })

  it('names each cable that ends at the group with how it wakes and when it last passed a signal', () => {
    const { container } = renderCard({
      inbound: {
        kind: 'patch',
        enabled: true,
        lines: [
          { id: 'c1', flowText: '구현 그룹 제출 → 검토 그룹', wakeText: wakeModeText('NOW'), activityText: '마지막 통과: T-9 · 3분 전' },
          { id: 'c2', flowText: '게이트 통과 → 검토 그룹', wakeText: wakeModeText('CARRY'), activityText: null },
        ],
      },
    })
    const text = container.textContent ?? ''
    expect(text).toContain('구현 그룹 제출 → 검토 그룹')
    expect(text).toContain('즉시 깨움 · 마지막 통과: T-9 · 3분 전')
    // A carry cable rides along with the next turn; the card must not call it a waker.
    expect(text).toContain(`다음 턴에 동봉 · ${KEEPER_CARD_TEXT.neverPassed}`)
    expect(text).not.toContain('깨우는 신호선')
  })

  it('says the group has no inbound cable in the open patch', () => {
    const { container } = renderCard()
    expect(container.textContent).toContain(KEEPER_CARD_TEXT.inboundGroup)
    expect(container.textContent).toContain(KEEPER_CARD_TEXT.noInboundGroup)
  })

  it('names the Keeper itself as where the cables end for a Keeper in no group', () => {
    const { container } = renderCard({ inboundTo: 'keeper', turn: null })
    expect(container.textContent).toContain(KEEPER_CARD_TEXT.inboundKeeper)
    expect(container.textContent).toContain(KEEPER_CARD_TEXT.noInboundKeeper)
  })

  it('says there is no patch instead of claiming the patch has no cable', () => {
    const { container } = renderCard({ inbound: { kind: 'no_patch' } })
    expect(container.textContent).toContain(KEEPER_CARD_TEXT.noPatch)
    expect(container.textContent).not.toContain(KEEPER_CARD_TEXT.noInboundGroup)
  })

  it('says a disabled patch passes no signal', () => {
    const { container } = renderCard({
      inbound: {
        kind: 'patch',
        enabled: false,
        lines: [{ id: 'c1', flowText: 'a → b', wakeText: wakeModeText('NOW'), activityText: null }],
      },
    })
    expect(container.textContent).toContain(KEEPER_CARD_TEXT.patchOff)
  })

  it('leaves the patchbay’s read of the model turn out while the list row says what the Keeper does', () => {
    // The patchbay is read again only when it changes, so its "no turn" can be older than the row.
    const { container } = renderCard({ turn: 'IDLE' })
    expect(container.textContent).toContain('T-12 · 로그인 오류 고치기')
    expect(container.querySelector('[data-testid="pb-keeper-card-turn-ada"]')).toBeNull()
  })

  it('leaves the patchbay’s read out when the list holds the Keeper with no row, because then no turn runs', () => {
    const { container } = renderCard({ facts: { kind: 'quiet' }, turn: 'BUSY' })
    expect(container.querySelector('[data-testid="pb-keeper-card-turn-ada"]')).toBeNull()
    expect(container.textContent).toContain(KEEPER_CARD_TEXT.quiet)
  })

  it('shows the patchbay’s read of a member’s model turn when the list is not read or does not hold the Keeper', () => {
    for (const facts of [{ kind: 'untold' }, { kind: 'unread' }] as const) {
      const { container, unmount } = renderCard({ facts, turn: 'BUSY' })
      expect(container.querySelector('[data-testid="pb-keeper-card-turn-ada"]')?.textContent).toContain(turnText('BUSY'))
      unmount()
      // A Keeper in no group has no such read.
      const direct = renderCard({ facts, turn: null })
      expect(direct.container.querySelector('[data-testid="pb-keeper-card-turn-ada"]')).toBeNull()
      direct.unmount()
    }
  })

  it('has a word for every member status', () => {
    expect([turnText('BUSY'), turnText('IDLE')]).toEqual(['턴이 진행 중이에요', '진행 중인 턴이 없어요'])
  })

  it('has a word for every wake mode', () => {
    expect([wakeModeText('NOW'), wakeModeText('AT_TICK'), wakeModeText('CARRY')]).toEqual([
      '즉시 깨움',
      '주기마다 모아서',
      '다음 턴에 동봉',
    ])
  })

  it.each([
    ['unread', KEEPER_CARD_TEXT.unread],
    ['quiet', KEEPER_CARD_TEXT.quiet],
  ] as const)('says the %s case in words', (kind, text) => {
    const { container } = renderCard({ facts: { kind } })
    expect(container.textContent).toContain(text)
  })

  it('opens the lane in the list and closes itself', () => {
    const onOpenLane = vi.fn()
    const onClose = vi.fn()
    const { container } = renderCard({ onOpenLane, onClose })
    fireEvent.click(container.querySelector('[data-testid="pb-keeper-card-open-l1"]') as HTMLButtonElement)
    expect(onOpenLane).toHaveBeenCalledWith('l1')
    fireEvent.click(container.querySelector('[aria-label="ada 상태 닫기"]') as HTMLButtonElement)
    expect(onClose).toHaveBeenCalledTimes(1)
  })

  it('offers no lane button when the page gave no way to open one', () => {
    const { container } = renderCard()
    expect(container.querySelector('[data-testid="pb-keeper-card-open-l1"]')).toBeNull()
  })
})
