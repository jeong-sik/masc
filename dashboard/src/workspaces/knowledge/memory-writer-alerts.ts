import type { WorldMemoryWriterAlarm, WorldMemoryWriterLevel } from '../../__generated__/MemoryTabWorldMemoryQuery.graphql'
import type { BilingualCopy } from '../../lib/copy'

export type WriterLevel = Exclude<WorldMemoryWriterLevel, '%future added value'>
export type WriterAlarm = Exclude<WorldMemoryWriterAlarm, '%future added value'>

// The server grades the whole writer once, even when it has several alarms.
export const writerLevels = {
  ERROR: { order: 0, tone: 'err', ko: '오류', en: 'Error' },
  WARN: { order: 1, tone: 'warn', ko: '경고', en: 'Warning' },
  OK: { order: 2, tone: null, ko: '정상', en: 'OK' },
} satisfies Record<WriterLevel, BilingualCopy & { order: number, tone: string | null }>

export const writerAlarms = {
  E1: { ko: '기억 저장소가 멈췄습니다.', en: 'The memory store stopped.' },
  E2: { ko: '첫 항목이 너무 커서 모든 모델이 거절했습니다.', en: 'The first item was too large for every model.' },
  E3: { ko: '마지막 읽기에 실패했습니다.', en: 'The last read failed.' },
  E4: { ko: '첫 항목을 단독으로도 읽지 못했습니다.', en: 'The first item could not be read even on its own.' },
  E5: { ko: '기억을 정리할 분량이 모든 모델의 한도를 넘었습니다.', en: 'The request to make room exceeded every model’s limit.' },
  W1: { ko: '읽기를 시작하거나 다시 시도하기를 기다립니다.', en: 'Waiting for a read to start or retry.' },
  W2: { ko: '마지막으로 확인한 요청과 기억 요약 사이에 빈 구간이 있습니다.', en: 'There is a gap between the memory summary and the last observed request.' },
  W3: { ko: '마지막 저장 때 기존 기억 없이 한 항목만 읽었습니다.', en: 'The last committed read used one item without prior memory.' },
} satisfies Record<WriterAlarm, BilingualCopy>

export function knownWriterLevel(level: unknown): level is WriterLevel {
  return typeof level === 'string' && Object.hasOwn(writerLevels, level)
}

export function knownWriterAlarms(codes: unknown): codes is readonly WriterAlarm[] {
  return Array.isArray(codes) && codes.every(code => typeof code === 'string' && Object.hasOwn(writerAlarms, code))
}
