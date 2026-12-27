import { directKeeper, isGone, isSilentEvent, type SceneLine } from './scene'
import { isTaken } from './waiting'

/** A hint shown in the picker and the actual order when a flow opens.
 * The host keeps the sender groups and pins their controls after opening. */
export interface LineOrder {
  readonly label: string
  readonly compare: (a: SceneLine, b: SceneLine) => number
  readonly showLastDelivery?: boolean
}

function measured(label: string, value: (line: SceneLine) => number | null, direction: 'high' | 'low'): LineOrder {
  return {
    label,
    compare: (a, b) => {
      const x = value(a), y = value(b)
      if (x === null) return y === null ? 0 : 1
      if (y === null) return -1
      return direction === 'high' ? y - x : x - y
    },
  }
}

/** Partition only by positive observations. Preserve the supplied order
 * among all other lines, including the ones the host couldn't observe. */
function first(label: string, matches: (line: SceneLine) => boolean): LineOrder {
  return { label, compare: (a, b) => Number(matches(b)) - Number(matches(a)) }
}

/** An unknown list of workers cannot establish that a queue is unattended. */
function unattended({ waiting }: SceneLine) {
  return waiting && waiting.count > 0 && waiting.takenBy?.length === 0 ? waiting : null
}

export const lineOrders = {
  volume: measured('전달 많은 순', line => line.delivered, 'high'),
  waiting: measured('대기 많은 순', line => line.waiting?.count ?? null, 'high'),
  unattended: measured('미착수 대기 많은 순', line => unattended(line)?.count ?? null, 'high'),
  oldest: measured('미착수 중 오래된 순', line => unattended(line)?.oldestAt ?? null, 'low'),
  lowVolume: measured('전달 적은 순', line => line.delivered, 'low'),
  silent: first('발행 중단 먼저', line => line.events.some(isSilentEvent)),
  recent: { ...measured('최근 전달 먼저', line => line.lastAt, 'high'), showLastDelivery: true },
  missing: first('사라진 수신처 먼저', line => isGone(line.to)),
  events: measured('이벤트 종류 많은 순', line => line.events.length, 'high'),
  direct: first('개별 수신 먼저', line => directKeeper(line.to) !== undefined),
  groups: first('그룹 수신 먼저', line => line.to.kind === 'group'),
  loss: measured('미전달 기록 먼저', line => line.lost?.at ?? null, 'high'),
  configured: { label: '설정 순서', compare: () => 0 },
  taken: first('작업 중인 곳 먼저', isTaken),
} as const satisfies Readonly<Record<string, LineOrder>>
