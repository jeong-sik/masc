/**
 * The Task the server found for an id, or why there is none.
 *
 * Each section of a Task's detail asks `taskInspection` for a part of its own,
 * because the Task can be in the backlog or in the archive, and says the same
 * when there is no Task to read that part of.
 */

/** What `taskInspection` answers. `task` holds what the asking query selects of it. */
type TaskInspectionAnswer<TaskPart> =
  | { readonly __typename: 'TaskInspectionBacklog'; readonly task: TaskPart }
  | { readonly __typename: 'TaskInspectionArchive'; readonly task: TaskPart }
  | { readonly __typename: 'TaskInspectionDeletionRecorded' }
  | { readonly __typename: 'TaskInspectionInvalidRequest'; readonly detail: string }
  | { readonly __typename: 'TaskInspectionNotObserved' }
  | { readonly __typename: 'TaskInspectionUnavailable' }
  | { readonly __typename: '%other' }

export type AskedTask<TaskPart> =
  | { readonly kind: 'found'; readonly task: TaskPart }
  | { readonly kind: 'not_found'; readonly reason: string }

const UNREAD_TASK = '이 Task가 어디에 있는지 확인하지 못했습니다.'

/**
 * The `refusal` of a read of `taskInspection`: the server could not look for
 * the Task, which says nothing about the Task. The sections of one Task share
 * the store's record of the answer, so an answer like this one would take away
 * what each of them shows.
 */
export function unreadTask(answer: { readonly taskInspection: { readonly __typename: string } }): string | null {
  return answer.taskInspection.__typename === 'TaskInspectionUnavailable' ? UNREAD_TASK : null
}

export function askedTask<TaskPart>(answer: TaskInspectionAnswer<TaskPart>): AskedTask<TaskPart> {
  switch (answer.__typename) {
    case 'TaskInspectionBacklog':
    case 'TaskInspectionArchive':
      return { kind: 'found', task: answer.task }
    case 'TaskInspectionDeletionRecorded':
      return { kind: 'not_found', reason: '이 Task는 삭제되었습니다.' }
    case 'TaskInspectionInvalidRequest':
      return { kind: 'not_found', reason: `서버가 이 Task id를 받지 않았습니다 (${answer.detail}).` }
    case 'TaskInspectionNotObserved':
      return { kind: 'not_found', reason: '이 Task는 현재 목록과 보관함 어디에도 없습니다.' }
    case 'TaskInspectionUnavailable':
      return { kind: 'not_found', reason: UNREAD_TASK }
    default: {
      // A member this screen does not read arrives under its own name.
      const unnamed: '%other' = answer.__typename
      return { kind: 'not_found', reason: `알 수 없는 응답입니다 (${unnamed}). 페이지를 새로고침하세요.` }
    }
  }
}
