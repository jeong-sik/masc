/** The Tasks tab's history section in a test: opening it, what it shows, and the server's answers. */

import { act } from '@testing-library/react'

interface HistoryEventFixture {
  readonly offset: number
  readonly event: unknown
}

/** The Task's global id, as the server writes it. */
export function taskGid(taskId: string): string {
  return btoa(`Task:${taskId}`)
}

/** The cursor the server gives an event: passed as `after`, it continues with the older ones. */
export function taskHistoryCursor(offset: number): string {
  return `after-${offset}`
}

/** `Task.history` with these events, newest first. */
export function gqlTaskHistoryPage(
  events: readonly HistoryEventFixture[],
  page: { readonly hasNextPage: boolean } = { hasNextPage: false },
) {
  const last = events.at(-1)
  return {
    edges: events.map(({ offset, event }) => ({
      cursor: taskHistoryCursor(offset),
      node: {
        __typename: 'TaskHistoryEvent',
        source: 'ACTIVITY',
        file: 'activity-events/2026-12/16.jsonl',
        offset,
        eventJson: JSON.stringify(event),
      },
    })),
    pageInfo: {
      endCursor: last === undefined ? null : taskHistoryCursor(last.offset),
      hasNextPage: page.hasNextPage,
    },
    problem: null,
  }
}

/** `Task.history` when the server stops on a problem: no edges and no further page. */
export function gqlTaskHistoryProblem(problem: { readonly __typename: string } & Record<string, unknown>) {
  return { ...gqlTaskHistoryPage([]), problem }
}

/** Answers `TaskHistorySectionQuery`, which reaches the Task by the id the list shows. */
export function gqlTaskHistoryFirstRead(
  taskId: string,
  history: object,
  foundIn: 'TaskInspectionBacklog' | 'TaskInspectionArchive' = 'TaskInspectionBacklog',
) {
  return { data: { taskInspection: { __typename: foundIn, task: { id: taskGid(taskId), history } } } }
}

/** Answers `TaskHistorySectionNextPageQuery`, which reaches the Task by its global id. */
export function gqlTaskHistoryNextRead(taskId: string, history: object) {
  return { data: { node: { __typename: 'Task', id: taskGid(taskId), history } } }
}

export function taskHistoryDisclosure(screen: HTMLElement): HTMLDetailsElement {
  const disclosure = screen.querySelector<HTMLDetailsElement>('[data-testid="task-history-disclosure"]')
  if (disclosure === null) throw new Error('no Task history section on the screen')
  return disclosure
}

/**
 * Opens or closes the section the way a click on its summary does. happy-dom
 * fires `toggle` itself when `open` changes, once, as a browser does.
 */
export function toggleTaskHistory(screen: HTMLElement): void {
  const disclosure = taskHistoryDisclosure(screen)
  act(() => { disclosure.open = !disclosure.open })
}

/** The `step-N` names of the events on the screen, in their order. */
export function shownTaskHistory(screen: HTMLElement): (string | undefined)[] {
  return [...screen.querySelectorAll('[data-testid="task-history-payload"]')]
    .map((payload) => /step-\d+/.exec(payload.textContent ?? '')?.[0])
}
