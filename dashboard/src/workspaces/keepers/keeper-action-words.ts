import type { BilingualCopy } from '../../lib/copy'

/** What the actions of the Keeper header are called, also where a sentence points at one. */
export const KEEPER_ACTION = {
  start: { ko: '켜기', en: 'Start' },
  pause: { ko: '일시정지', en: 'Pause' },
  resume: { ko: '재개', en: 'Resume' },
  interrupt: { ko: '현재 턴 중단', en: 'Stop this turn' },
  shutdown: { ko: '바로 끄기', en: 'Shut down now' },
  delete: { ko: '삭제', en: 'Delete' },
} as const satisfies Readonly<Record<string, BilingualCopy>>
