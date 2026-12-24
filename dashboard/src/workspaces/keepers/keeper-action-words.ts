import type { BilingualCopy } from '../../lib/copy'

/** What the actions of the Keeper header are called, also where a sentence points at one. */
export const KEEPER_ACTION = {
  start: { ko: '켜기', en: 'Start' },
  pause: { ko: '잠시 멈추기', en: 'Pause' },
  resume: { ko: '이어서 하기', en: 'Resume' },
  interrupt: { ko: '하던 일 멈추기', en: 'Stop this turn' },
  shutdown: { ko: '바로 끄기', en: 'Shut down now' },
  delete: { ko: '삭제', en: 'Delete' },
} as const satisfies Readonly<Record<string, BilingualCopy>>
