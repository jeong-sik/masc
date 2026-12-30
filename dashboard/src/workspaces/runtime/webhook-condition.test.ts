import { describe, expect, it } from 'vitest'
import { conditionFields, conditionRows, decodeCondition, readConditionRows, type ConditionDraft } from './webhook-condition'
import { draftEventKey, eventKeyText } from './webhook-event-key'

const amount: ConditionDraft = { pointer: '/amount', comparison: 'gte', value: '50000' }

describe('수신 조건 편집', () => {
  it('조건을 다시 열고 저장해도 경로, 자료형, 앞뒤 공백, 빈 문자열이 남는다', () => {
    const wire = {
      '/': '', '/amount': { gte: 50000 }, '/status': '50000', '/a~1b/~0': ' paid ',
      '/ spaced ': 'one\ntwo', '/debit': { lt: -10 }, '/count': { gt: 0 }, '/id': { lte: Number.MAX_SAFE_INTEGER },
      '/line\r\n/tenant': 'a\r\nb', '/quoted': '"original"',
      '/action': ['open', 'ready, now', 'with\r\nlines', ''], '/draft': false,
      '/valid': true, '/string': 'false',
    }
    const edited = readConditionRows(conditionRows(decodeCondition(wire, 'fixture')))
    if (!edited.ok) throw new Error(edited.error)
    expect(conditionFields(edited.value)).toEqual(wire)
  })

  it('경로의 줄바꿈과 끝 공백은 JSON 문자열로 직접 지정해야 한다', () => {
    for (const pointer of ['/amount ', '/amount\n', '/amount\t', '/amount\r\n/id']) {
      expect(readConditionRows([{ ...amount, pointer }]).ok).toBe(false)
      expect(readConditionRows([{ ...amount, pointer: JSON.stringify(pointer) }])).toEqual({
        ok: true, value: { [pointer]: { operator: 'gte', threshold: 50000 } },
      })
    }
  })

  it('비교 방법으로 정수와 문자열을 구분한다', () => {
    expect(readConditionRows([amount])).toEqual({
      ok: true, value: { '/amount': { operator: 'gte', threshold: 50000 } },
    })
    expect(readConditionRows([{ ...amount, comparison: 'exact' }])).toEqual({ ok: true, value: { '/amount': '50000' } })
    expect(readConditionRows([])).toEqual({ ok: true, value: {} })
  })

  it('부동 소수점으로 읽었을 때 반올림되는 값과 중복 경로를 거절한다', () => {
    for (const value of ['', ' ', '5e4', '50,000', '50000.0', '49999.9999999999999', '0xFF', '9007199254740992', '-9007199254740992']) {
      expect(readConditionRows([{ ...amount, value }]).ok).toBe(false)
    }
    for (const pointer of ['', 'amount', '/a~', '/bad~2', ' /amount']) {
      expect(readConditionRows([{ ...amount, pointer }]).ok).toBe(false)
    }
    expect(readConditionRows([amount, { ...amount, comparison: 'lt' }]).ok).toBe(false)
    expect(readConditionRows([amount, { ...amount, pointer: '"/amount"' }]).ok).toBe(false)
    for (const value of ['42', 'null', '{ "key": "value" }', '"unterminated']) {
      expect(readConditionRows([{ ...amount, comparison: 'json-string', value }]).ok).toBe(false)
    }
  })

  it('사건 번호를 고치지 않아도 바뀐 조건이 보는 경로를 확인한다', () => {
    const held = { eventKey: ['/order ', '/status'] }
    const draft = { protocol: 'hmac_sha256_v1', eventKey: eventKeyText(held.eventKey) } as const
    expect(draftEventKey(draft, { '/order ': ' a ' })).toEqual({ ok: true, value: held.eventKey })
    const next = readConditionRows([amount])
    if (!next.ok) throw new Error(next.error)
    expect(draftEventKey(draft, next.value).ok).toBe(false)
    expect(draftEventKey({ ...draft, eventKey: '/order\n/amount' }, next.value))
      .toEqual({ ok: true, value: ['/order', '/amount'] })
    expect(draftEventKey({ ...draft, eventKey: '' }, next.value)).toEqual({ ok: true, value: [] })
  })

  it('사건 번호에 한 줄을 더해도 앞서 고른 칸을 합치거나 쪼개지 않는다', () => {
    const fields = ['/order ', '/order', '/order\n/tenant', '/status']
    const key = (eventKey: string) => draftEventKey({ protocol: 'hmac_sha256_v1', eventKey }, {})
    expect(key(eventKeyText(fields) + '\n/amount')).toEqual({ ok: true, value: [...fields, '/amount'] })
    expect(key('/order\n"/order"').ok).toBe(false)
    expect(key('"/order').ok).toBe(false)
  })
})
