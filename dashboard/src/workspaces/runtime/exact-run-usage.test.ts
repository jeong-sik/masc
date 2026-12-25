import { describe, expect, it } from 'vitest'
import { parseSlotObservations } from '../../api/exact-slot-observations'
import { slotObservation } from '../../api/fixtures/exact-slot-observations'
import { exactRunTokenLines } from './exact-run-usage'

const wireUsage = (input: number, output: number) => ({
  input_tokens: input, output_tokens: output, cache_read_input_tokens: 0, cache_creation_input_tokens: 0,
})
const answering = { inputTokens: 3, outputTokens: 1, cacheReadInputTokens: 0, cacheCreationInputTokens: 0 }
const visit = (id: string, overrides: Record<string, unknown> = {}) =>
  slotObservation({ slot_id: id, call_id: id, ...overrides })
const reports = (visits: ReturnType<typeof visit>[]) =>
  parseSlotObservations({ state: 'available', observations: visits })

describe('observed HTTP generation spend', () => {
  it('counts each physical call once, including rejected generations, while exposing missing reports', () => {
    const a = visit('a', { usage: { ...wireUsage(17, 4), cache_read_input_tokens: 12 } })
    const d = visit('d', { outcome: ['Accepted'], usage: wireUsage(3, 1) })
    const cli = visit('cli', { binding: ['Official_client'], call_id: null })
    const lines = exactRunTokenLines(reports([a, a, visit('b'), visit('b', { usage: wireUsage(5, 2) }),
      visit('c'), visit('not-sent', { generation_dispatched: false }), d, cli]), answering, 'd')
    expect(lines).toHaveLength(3)
    expect(lines[0]).toContain('4건 중 3건')
    expect(lines[0]).toContain('25토큰')
    expect(lines[0]).toContain('7토큰')
    expect(lines[1]).toContain('CLI')
    expect(lines[2]).toContain('3토큰')
    expect(lines[2]).toContain('1토큰')
  })

  it('keeps unreported and explicitly reported zero distinct and totals safe integers exactly', () => {
    expect(exactRunTokenLines(reports([visit('a')]), null, null)).toEqual(['관측된 HTTP 생성 요청 1건 중 0건 사용량 보고'])
    expect(exactRunTokenLines(reports([visit('a', { usage: wireUsage(0, 0) })]), null, null)[0]).toContain('입력 0토큰 · 출력 0토큰')
    const max = Number.MAX_SAFE_INTEGER
    const observed = reports([visit('a', { usage: wireUsage(max, 1) }), visit('b', { usage: wireUsage(2, 1) })])
    expect(exactRunTokenLines(observed, null, null)[0]).toContain('9,007,199,254,740,993')
  })

  it('refuses conflicting bindings or usage and a missing physical ID', () => {
    const a = visit('a', { usage: wireUsage(9, 3) })
    for (const second of [visit('a', { usage: wireUsage(8, 3) }), visit('a', { slot_id: 'b' }),
      visit('a', { request_body_sha256: 'e'.repeat(64) }), visit('a', { flow_id: 'other' }),
      visit('a', { call_id: null })]) {
      const lines = exactRunTokenLines(reports([a, second]), answering, 'd')
      expect(lines[0]).toContain('합계를 확인할 수 없습니다')
      expect(lines[1]).toBe('선택된 응답 · 입력 3토큰 · 출력 1토큰')
    }
  })

  it('retains an older answering report and only suppresses a repeated label for its observed accepted slot', () => {
    expect(exactRunTokenLines(undefined, answering, 'd')).toEqual(['선택된 응답 · 입력 3토큰 · 출력 1토큰'])
    const accepted = reports([visit('d', { outcome: ['Accepted'], usage: wireUsage(3, 1) })])
    expect(exactRunTokenLines(accepted, answering, 'd')).toHaveLength(1)
    expect(exactRunTokenLines(accepted, answering, 'other')).toHaveLength(2)
  })

  it('withholds coverage for a single or repeated snapshot without its flow or body evidence', () => {
    for (const missing of [{ flow_id: null }, { request_body_sha256: null },
      { flow_id: null, request_body_sha256: null }, { request_body_sha256: 'not-a-digest' }]) {
      const row = visit('a', { usage: wireUsage(9, 3), ...missing })
      for (const snapshots of [[row], [row, row]]) {
        const state = reports(snapshots)
        expect(state.state).toBe('available')
        expect(exactRunTokenLines(state, answering, 'd')).toEqual([
          'HTTP 생성 요청의 호출 기록이 누락되었거나 서로 달라 토큰 합계를 확인할 수 없습니다.',
          '선택된 응답 · 입력 3토큰 · 출력 1토큰',
        ])
      }
    }
  })
})
