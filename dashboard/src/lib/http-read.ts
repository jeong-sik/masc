/** A temporary HTTP failure may be retried by a reader. Each caller owns
 * scheduling, cancellation and whether to keep unsubmitted drafts. */
export function transientReadStatus(status: number | null) {
  return status !== null && (status === 408 || status === 429 || status >= 500)
}
