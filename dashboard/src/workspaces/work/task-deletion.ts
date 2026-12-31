/**
 * `POST /api/v1/dashboard/tasks/delete`: deletes one Task, and finishes the
 * cleanup of one that is already deleted.
 *
 * The Task is gone once the server answers 200. Its Goal links, the Keeper
 * that still named it as the current one, and the copies of the backlog are
 * cleaned after that, and the answer names what it could not finish.
 */

import { runOutboxMutation } from '../../core/mutation-outbox'
import { apiMutate, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { Schema } from '../../lib/wire-schema'

const TaskDeletionSchema = Schema.Struct({
  errors: Schema.Array(Schema.String),
})

export interface TaskDeletion {
  /** What the cleanup could not finish, in the server's words. */
  readonly unfinished: readonly string[]
}

function decodeTaskDeletion(raw: unknown): TaskDeletion {
  return { unfinished: Schema.decodeUnknownSync(TaskDeletionSchema)(raw).errors }
}

export function deleteTask(
  taskId: string,
  options?: { readonly confirmRetry?: boolean },
): Promise<Result<TaskDeletion, ApiError>> {
  return runOutboxMutation(
    {
      domain: 'task',
      actionKind: 'task_delete',
      targetId: taskId,
      payload: { task_id: taskId },
      confirmRetry: options?.confirmRetry,
    },
    () => apiMutate('POST', '/api/v1/dashboard/tasks/delete', { task_id: taskId }, { decode: decodeTaskDeletion }),
  )
}
