// Centralized dashboard constants.
// Change a value here to adjust behavior across the entire dashboard.

// Shared by task and confirmation lists so transport can revalidate the same representation.
export const WORK_PLANNING_PATH = '/api/v1/dashboard/planning?view=work'

// --- HTTP timeouts (milliseconds) ---
// Backend dashboard timeout is 30s; frontend must wait slightly longer.
export const DEFAULT_GET_TIMEOUT_MS = 35_000
export const DEFAULT_POST_TIMEOUT_MS = 30_000
// --- Transport retry (milliseconds) ---
// A read that failed at the transport (a 5xx, a network error or its
// deadline) is read again after BASE·2^(n−1), at most MAX, plus up to JITTER.
// A successful observation is read again only when the server announces a
// change, never on a timer.
export const TRANSPORT_RETRY_BASE_MS = 1_000
export const TRANSPORT_RETRY_MAX_MS = 30_000
export const TRANSPORT_RETRY_JITTER_MS = 1_000

// --- Refresh & debounce (milliseconds) ---
export const WORK_READ_COALESCE_MS = 450
