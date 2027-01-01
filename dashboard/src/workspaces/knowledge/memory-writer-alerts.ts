import type { WorldMemoryWriterAlarm, WorldMemoryWriterBacklog, WorldMemoryWriterLevel } from '../../__generated__/MemoryTabWorldMemoryQuery.graphql'
import type { BilingualCopy } from '../../lib/copy'

export type WriterLevel = Exclude<WorldMemoryWriterLevel, '%future added value'>
export type WriterBacklog = Exclude<WorldMemoryWriterBacklog, '%future added value'>
export type WriterAlarm = Exclude<WorldMemoryWriterAlarm, '%future added value'>

// The server grades the whole writer once, even when it has several alarms.
export const writerLevels = {
  ERROR: { order: 0, tone: 'err', ko: '오류', en: 'Error' },
  WARN: { order: 1, tone: 'warn', ko: '경고', en: 'Warning' },
  OK: { order: 2, tone: null, ko: '정상', en: 'OK' },
} satisfies Record<WriterLevel, BilingualCopy & { order: number, tone: string | null }>

export const writerBacklogs = {
  NO_OPEN_STORE: { ko: '남은 기록 확인 불가', en: 'No open store' },
  CAUGHT_UP: { ko: '읽을 기록 없음', en: 'No unread records' },
  PENDING: { ko: '읽을 기록 있음', en: 'Unread records' },
  PAUSED: { ko: '읽을 기록 있음 · 자동 읽기 꺼짐', en: 'Unread records · automatic reading off' },
  CHECK_FAILED: { ko: '남은 기록 확인 실패', en: 'Could not check for unread records' },
} satisfies Record<WriterBacklog, BilingualCopy>

const writerAlarms = {
  E1: { ko: '기억 저장소가 멈췄습니다.', en: 'The memory store stopped.' },
  E2: { ko: '첫 항목이 너무 커서 모든 모델이 거절했습니다.', en: 'The first item was too large for every model.' },
  E3: { ko: '마지막 읽기에 실패했습니다.', en: 'The last read failed.' },
  E4: { ko: '첫 항목을 단독으로도 읽지 못했습니다.', en: 'The first item could not be read even on its own.' },
  E5: { ko: '기억을 정리할 분량이 모든 모델의 한도를 넘었습니다.', en: 'The request to make room exceeded every model’s limit.' },
  W1: { ko: '읽기를 시작하거나 다시 시도하기를 기다립니다.', en: 'Waiting for a read to start or retry.' },
  W2: {
    ko: '마지막으로 확인한 요청과 기억 요약 사이에 빈 구간이 있습니다. 결정을 이어 가기 전에 대화 원문을 확인하세요.',
    en: 'The last observed request leaves a gap after the memory summary. Check the original conversation before acting.',
  },
  W3: { ko: '마지막 저장 때 기존 기억 없이 한 항목만 읽었습니다.', en: 'The last committed read used one item without prior memory.' },
} satisfies Record<WriterAlarm, BilingualCopy>

export function writerAlarmWords(code: WriterAlarm, backlog: WriterBacklog, hasLane: boolean | null): BilingualCopy {
  if (code !== 'W1') return writerAlarms[code]
  if (backlog === 'CHECK_FAILED') {
    return { ko: '먼저 턴 기록을 확인하세요.', en: 'Check the turn log first.' }
  }
  if (hasLane === false) {
    return { ko: '이 작업에 쓸 모델이 없습니다. 기억 정리 모델 설정을 확인하세요.', en: 'No model is assigned. Check the memory job settings.' }
  }
  return writerAlarms[code]
}

export function knownWriterBacklog(backlog: unknown): backlog is WriterBacklog {
  return typeof backlog === 'string' && Object.hasOwn(writerBacklogs, backlog)
}

export function knownWriterLevel(level: unknown): level is WriterLevel {
  return typeof level === 'string' && Object.hasOwn(writerLevels, level)
}

export function knownWriterAlarms(codes: unknown): codes is readonly WriterAlarm[] {
  return Array.isArray(codes) && codes.every(code => typeof code === 'string' && Object.hasOwn(writerAlarms, code))
}
