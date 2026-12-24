import type { Task } from './types'

/** `unreadable` is a stored note the server cannot decode. The server keeps it
 *  as it is (#38219), so it is not a note with empty fields. */
export type StoredHandoff =
  | { kind: 'absent' }
  | { kind: 'readable'; context: NonNullable<Task['handoff_context']> }
  | { kind: 'unreadable' }
