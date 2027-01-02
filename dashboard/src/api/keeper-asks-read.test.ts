import { describe, expect, it } from 'vitest'
import type { KeeperAsksOpenQuery } from '../__generated__/KeeperAsksOpenQuery.graphql'
import type { KeeperAskResolutionQuery } from '../__generated__/KeeperAskResolutionQuery.graphql'
import {
  mapRelayKeeperAskResolutionResult,
  mapRelayOpenKeeperAsksResult,
} from './keeper-asks-read'

type OpenResult = KeeperAsksOpenQuery['response']['keeperAsks']
type ResolutionResult = KeeperAskResolutionQuery['response']['keeperAsks']

describe('keeper-asks-read Relay mappers', () => {
  it('maps KeeperAsksList open rows, skips answered/withdrawn, and drops unknown mode questions', () => {
    const payload: OpenResult = {
      __typename: 'KeeperAsksList',
      asks: [
        {
          askId: 'ask-open',
          keeperName: 'sangsu',
          askedAt: 1_796_960_000,
          pushedToOperator: true, viewerCanAnswer: true,
          context: 'Need operator decision',
          returnsTo: 'SLACK_CONVERSATION',
          questions: [
            {
              questionId: 'q1',
              header: 'Target',
              prompt: 'Pick target',
              mode: 'SINGLE',
              freeText: { hint: 'reason' },
              choices: [{ choiceId: 'c1', label: 'A', description: 'First option' }],
            },
            {
              questionId: 'q2',
              header: 'Flags',
              prompt: 'Pick flags',
              mode: 'MULTI',
              freeText: { hint: null },
              choices: [],
            },
            {
              questionId: 'q-future',
              header: 'Future',
              prompt: 'Future mode',
              mode: '%future added value',
              freeText: { hint: null },
              choices: [],
            },
          ],
          resolution: { __typename: 'KeeperAskOpen', open: true },
        },
        {
          askId: 'ask-answered',
          keeperName: 'sangsu',
          askedAt: 1_796_960_001,
          pushedToOperator: false, viewerCanAnswer: true,
          context: null,
          returnsTo: 'KEEPER',
          questions: [],
          resolution: { __typename: 'KeeperAskAnswered', answeredAt: 1_796_960_010 },
        },
        {
          askId: 'ask-withdrawn',
          keeperName: 'sangsu',
          askedAt: 1_796_960_002,
          pushedToOperator: null, viewerCanAnswer: true,
          context: null,
          returnsTo: 'KEEPER',
          questions: [],
          resolution: { __typename: 'KeeperAskWithdrawn', withdrawnAt: 1_796_960_020 },
        },
      ],
    }

    const res = mapRelayOpenKeeperAsksResult(payload)
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(res.value).toHaveLength(1)
    expect(res.value[0]).toEqual({
      askId: 'ask-open',
      keeper: 'sangsu',
      askedAt: 1_796_960_000,
      context: 'Need operator decision',
      pushedToOperator: true,
      viewerCanAnswer: true,
      returnsTo: 'SLACK_CONVERSATION',
      promptSummary: 'Pick target',
      questionCount: 3,
      questions: [
        {
          questionId: 'q1',
          header: 'Target',
          prompt: 'Pick target',
          mode: 'single',
          freeTextHint: 'reason',
          choices: [{ choiceId: 'c1', label: 'A', description: 'First option' }],
        },
        {
          questionId: 'q2',
          header: 'Flags',
          prompt: 'Pick flags',
          mode: 'multi',
          freeTextHint: null,
          choices: [],
        },
      ],
      revision: 'a-1796960000',
    })
  })

  it('never reports an empty or shortened queue for a damaged open ask', () => {
    const choice = { choiceId: 'id', label: 'ship', description: null }
    const q = {
      questionId: 'q', header: 'Release', prompt: 'When?', mode: 'SINGLE',
      freeText: { hint: null }, choices: [choice],
    }
    const row = {
      keeperName: 'ada', askId: 'ask', askedAt: 10, context: null, returnsTo: 'KEEPER',
      viewerCanAnswer: true, pushedToOperator: false, questions: [q],
      resolution: { __typename: 'KeeperAskOpen', open: true },
    }
    const read = (...asks: unknown[]) => mapRelayOpenKeeperAsksResult({ __typename: 'KeeperAsksList', asks } as OpenResult)
    expect(read()).toEqual({ ok: true, value: [] })
    expect(read(row)).toMatchObject({ ok: true, value: [{ askId: 'ask', questionCount: 1 }] })
    for (const patch of [
      { askId: ' ' }, { keeperName: ' ada' }, { askedAt: null },
      { resolution: null }, { resolution: { ...row.resolution, open: false } },
      { questions: null }, { questions: [] }, { questions: [null] }, { questions: [q, q] },
      ...[
        { questionId: '' }, { header: ' ' }, { prompt: null }, { mode: null },
        { choices: null }, { choices: [null] }, { choices: [choice, choice] },
        { choices: [choice, { ...choice, choiceId: '' }] },
        { choices: [choice, { ...choice, choiceId: 'two', label: ' ' }] },
      ].map(change => ({ questions: [{ ...q, ...change }] })),
    ]) {
      const bad = { ...row, ...patch }
      expect(read(bad), JSON.stringify(patch)).toMatchObject({ ok: false, error: { kind: 'decode' } })
      expect(read({ ...row, askId: 'other' }, bad).ok).toBe(false)
    }
    expect(read(null).ok).toBe(false)
    expect(read(row, row).ok).toBe(false)
    expect(read(row, { ...row, keeperName: 'other' }, { ...row, askId: 'third' })).toMatchObject({
      ok: true, value: [
        { keeper: 'ada', askId: 'ask' },
        { keeper: 'other', askId: 'ask' },
        { keeper: 'ada', askId: 'third' },
      ],
    })
    expect(read(row, { ...row, askId: ' ask ' })).toMatchObject({
      ok: true, value: [{ askId: 'ask' }, { askId: ' ask ' }],
    })
    expect(read({ ...row, viewerCanAnswer: 'false' })).toMatchObject({ ok: true, value: [{ viewerCanAnswer: false }] })
    // Identifiers are scoped to their parent and are sent exactly as issued.
    const key = '\u00a0'
    const nonBreaking = { questionId: key, choices: [{ choiceId: key }] }
    expect(read(row, { ...row, askId: key, questions: [
      { ...q, questionId: key, choices: [{ ...choice, choiceId: key }] },
    ] })).toMatchObject({ ok: true, value: [
      { askId: 'ask' }, { askId: key, questions: [nonBreaking] },
    ] })
    const other = { ...q, questionId: ' q ', choices: [choice, { ...choice, choiceId: ' id ' }] }
    expect(read({ ...row, questions: [q, other] })).toMatchObject({
      ok: true, value: [{ questions: [{ questionId: 'q' }, {
        questionId: ' q ', choices: [{ choiceId: 'id' }, { choiceId: ' id ' }],
      }] }],
    })
  })

  it('refuses the list when a question is in a state this build does not know', () => {
    const res = mapRelayOpenKeeperAsksResult({
      __typename: 'KeeperAsksList',
      asks: [{
        askId: 'ask-later-state',
        keeperName: 'sangsu',
        askedAt: 1_796_960_003,
        pushedToOperator: null, viewerCanAnswer: true,
        context: null,
        returnsTo: 'KEEPER',
        questions: [],
        resolution: { __typename: '%other' },
      }],
    })
    expect(res.ok).toBe(false)
    if (!res.ok) {
      expect(res.error).toMatchObject({ kind: 'decode', code: 'unknown_keeper_ask_resolution', retryable: false })
    }
  })

  it('maps KeeperAsksNotFound, KeeperAsksUnavailable, %other, and null fail-closed', () => {
    const notFound = mapRelayOpenKeeperAsksResult({
      __typename: 'KeeperAsksNotFound',
      keeperName: 'ghost',
      detail: 'Unknown keeper',
    })
    expect(notFound.ok).toBe(false)
    if (!notFound.ok) {
      expect(notFound.error.kind).toBe('not_found')
      expect(notFound.error.code).toBe('keeper_not_found')
      expect(notFound.error.message).toBe('Unknown keeper')
    }

    const unavailable = mapRelayOpenKeeperAsksResult({
      __typename: 'KeeperAsksUnavailable',
      detail: 'Store locked',
    })
    expect(unavailable.ok).toBe(false)
    if (!unavailable.ok) {
      expect(unavailable.error.kind).toBe('server')
      expect(unavailable.error.status).toBe(503)
      expect(unavailable.error.retryable).toBe(true)
      expect(unavailable.error.message).toBe('Store locked')
    }

    const other = mapRelayOpenKeeperAsksResult({ __typename: '%other' })
    expect(other.ok).toBe(false)
    if (!other.ok) {
      expect(other.error.kind).toBe('decode')
      expect(other.error.code).toBe('invalid_keeper_asks_union')
    }

    const missing = mapRelayOpenKeeperAsksResult(null)
    expect(missing.ok).toBe(false)
    if (!missing.ok) {
      expect(missing.error.kind).toBe('decode')
      expect(missing.error.code).toBe('decode_failed')
    }
  })

  it('maps KeeperAskResolutionQuery across answered, withdrawn, open, and error variants', () => {
    const list: ResolutionResult = {
      __typename: 'KeeperAsksList',
      asks: [
        {
          askId: 'ask-ans',
          resolution: { __typename: 'KeeperAskAnswered', answeredAt: 1_796_960_100 },
        },
        {
          askId: 'ask-wd',
          resolution: {
            __typename: 'KeeperAskWithdrawn',
            withdrawnAt: 1_796_960_200,
            reason: 'Superseded',
          },
        },
        {
          askId: 'ask-open',
          resolution: { __typename: 'KeeperAskOpen', open: true },
        },
        {
          askId: 'ask-other',
          resolution: { __typename: '%other' },
        },
      ],
    }

    expect(mapRelayKeeperAskResolutionResult(list, 'ask-ans')).toEqual({
      state: 'answered',
      at: 1_796_960_100_000,
    })
    expect(mapRelayKeeperAskResolutionResult(list, 'ask-wd')).toEqual({
      state: 'withdrawn',
      at: 1_796_960_200_000,
      reason: 'Superseded',
    })
    expect(mapRelayKeeperAskResolutionResult({
      ...list, asks: [...list.asks, { askId: 'ask-ans', resolution: { __typename: 'KeeperAskOpen', open: true } }],
    }, 'ask-ans')).toBeNull()
    expect(mapRelayKeeperAskResolutionResult(list, 'ask-open')).toBeNull()
    expect(mapRelayKeeperAskResolutionResult(list, 'ask-other')).toBeNull()
    expect(mapRelayKeeperAskResolutionResult(list, 'missing')).toBeNull()
    expect(mapRelayKeeperAskResolutionResult({ __typename: 'KeeperAsksNotFound', detail: 'no' }, 'ask-ans')).toBeNull()
    expect(mapRelayKeeperAskResolutionResult({ __typename: 'KeeperAsksUnavailable', detail: 'down' }, 'ask-ans')).toBeNull()
    expect(mapRelayKeeperAskResolutionResult({ __typename: '%other' }, 'ask-ans')).toBeNull()
    expect(mapRelayKeeperAskResolutionResult(null, 'ask-ans')).toBeNull()
  })
})
