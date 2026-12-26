/** Small made-up scenes for tests. */

import { DAY_SLOTS, FLOW_TINTS, HALF_HOUR_SEC, type LanesScene, type SceneEnd, type SceneFlow, type SceneKeeper } from '../scene'

export const NOW = 1_800_000_000

export const keeper = (name: string, more: Partial<SceneKeeper> = {}): SceneKeeper => ({
  name, group: null, activity: 'idle', turnStartedAt: null, doing: null, tool: null, task: null, tail: null,
  backlog: 0, queued: [], scheduled: null, contextPct: null, turns: null, ...more,
})
export const working = (name: string, backlog = 0): SceneKeeper => keeper(name, { activity: 'turning', turnStartedAt: NOW - 60, backlog })
export const end = (name: string, keepers: readonly string[] = [name]): SceneEnd => ({ key: `keeper:${name}`, kind: 'keeper', title: name, keepers })

/** A flow that brought so many to each of these Keepers. */
export function flow(id: string, tint: number, reached: readonly (readonly [string, number | null])[]): SceneFlow {
  const passage = (delivered: number | null) => ({ day: null, delivered, lastAt: null, waiting: null, lost: null })
  const sum = reached.reduce((all, [, n]) => all + (n ?? 0), 0)
  return {
    id, name: `flow ${id}`, description: '', on: true, owner: 'shared', canChange: true, holdsRules: false, tint, ...passage(sum),
    lines: reached.map(([name, n]) => ({ id: `${id}/${name}`, from: end('sender'), to: end(name), carries: [], silent: [], wakes: [], ...passage(n) })),
    receivers: reached.map(([name, n]) => ({ end: end(name), ...passage(n) })),
  }
}

export const scene = (keepers: readonly SceneKeeper[], flows: readonly SceneFlow[], more: Partial<LanesScene> = {}): LanesScene => ({
  dayStartsAt: NOW - 86_400, keepers, groups: [], flows, asks: [], diskPct: null, laying: [], ...more,
})

/** Seven queued for the whole group, one for its member alone. */
export function mixedQueues(members: readonly string[], delivered: number): LanesScene {
  const base = flow('inbox', 0, [['team', delivered], ['ada', 1]])
  const team: SceneEnd = { key: 'group:team', kind: 'group', title: 'Team', keepers: members }
  const personal = { count: 1, oldestAt: NOW - 30, takenBy: [] }
  const group = { count: 7, oldestAt: NOW - 300, takenBy: [] }
  const both = { ...group, count: 8 }
  return scene(members.map(name => working(name)), [{
    ...base, waiting: both,
    lines: base.lines.map((line, i) => i === 0 ? { ...line, to: team, waiting: group } : { ...line, waiting: personal }),
    receivers: base.receivers.map((r, i) => i === 0 ? { ...r, end: team, waiting: group } : { ...r, waiting: personal }),
  }], { groups: [{ id: 'team', name: 'Team', members }] })
}

const desks = ['morning', 'valley', 'quiet', 'blue', 'silver', 'paper', 'spring', 'velvet', 'night', 'snow']
const roles = ['editor', 'reader', 'maker', 'printer', 'weaver', 'painter', 'listener', 'carver']
const topics = ['아침 소식', '문서 검토 요청', '새 원고 편집', '디자인 확인', '사진과 기록', '변경 내역', '독자 편지', '오늘의 주문', '프로젝트 알림']

/** The same distribution and labels for layout tests and real browser measurements. */
export function sample(count: number, routes: number): LanesScene {
  const people = Array.from({ length: count }, (_, i) => keeper(
    desks[i % desks.length] + '-' + roles[Math.floor(i / desks.length) % roles.length] + (i >= desks.length * roles.length ? '-' + i : ''),
    {
      activity: i % 4 === 0 ? 'turning' : 'idle',
      turnStartedAt: i % 4 === 0 ? NOW - 53 * (i + 1) : null,
      backlog: i === 2 ? null : i % 3 === 0 ? Math.max(0, 35 - i) : 0,
      tail: i % 4 === 0 ? '두 원고를 대조하고 제목을 다시 살피고 있어요.' : null,
      contextPct: i === 0 ? 78 : null,
    },
  ))
  const flows = Array.from({ length: routes }, (_, i) => {
    const entries = people.slice(i * 3, i * 3 + (i % 4) + 1)
    const day = Array.from({ length: DAY_SLOTS }, (_, j) =>
      (j * 7 + i) % 5 === 0 ? 0 : Math.floor((1 + (i * 3 + j) % 9) * routes / (i + 1)))
    const total = day.reduce((a, b) => a + b, 0)
    const reach = entries.map(({ name }, j) => [name, Math.floor(total / entries.length) + Number(j < total % entries.length)] as const)
    return {
      ...flow('flow-' + i, i % FLOW_TINTS, reach),
      name: topics[i % topics.length] + (i >= topics.length ? ' ' + (i + 1) : ''),
      day: i === 4 ? null : day, delivered: i === 4 ? null : total, on: i !== 5,
      canChange: i !== 3, owner: i === 3 ? 'other' as const : 'shared' as const,
    }
  })
  return scene(people, flows, {
    dayStartsAt: (Math.floor(NOW / HALF_HOUR_SEC) - DAY_SLOTS + 1) * HALF_HOUR_SEC,
    diskPct: 62,
    asks: people.slice(0, 2).map((k, i) => ({
      id: 'ask-' + i, keeper: k.name, askedAt: NOW - (2 - i) * 480, questionCount: 1, canAnswer: true,
      text: i === 0 ? '오늘의 첫 소식을 독자에게 전할까요?' : '두 번째 사진은 어느 쪽으로 할까요?',
    })),
  })
}
