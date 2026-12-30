/**
 * What a failed write says about the server's state. Both views of Runtime →
 * Prompts read every failed override and preset answer through this one
 * function.
 */

import type { ApiErrorKind } from '../../core'

export type WriteFailure = 'refused' | 'unknown'

export function failureOutcome(kind: ApiErrorKind): WriteFailure {
  switch (kind) {
    // The server answered that it did not do it.
    case 'unauthorized':
    case 'forbidden':
    case 'csrf_rejected':
    case 'not_found':
    case 'conflict_cas':
    case 'validation':
      return 'refused'
    // An unreadable 2xx or a lost answer cannot tell us what the server did.
    case 'decode':
    case 'server':
    case 'network':
    case 'timeout':
    case 'aborted':
    case 'epoch_stale':
      return 'unknown'
  }
}
