/**
 * The dashboard's service worker location: the server serves its script at this
 * exact path (`lib/server/server_routes_http_pages.ml`), so its scope is `/dashboard/`.
 *
 * Kept in `core/` so `sw-registration.ts` has no dependency on `shell/`.
 */
export const DASHBOARD_WORKER_SCOPE = '/dashboard/'
export const DASHBOARD_WORKER_URL = `${DASHBOARD_WORKER_SCOPE}sw.js`
