/**
 * Registers the dashboard service worker (`/dashboard/sw.js` at scope `/dashboard/`)
 * and triggers `registration.update()` after server outages/restarts so a
 * freshly deployed bundle's worker activates promptly.
 */

import { DASHBOARD_WORKER_SCOPE, DASHBOARD_WORKER_URL } from '../shell/notifications/wait-notice'
import { isServerAway, serverBoot } from './server-boot'

export interface ServiceWorkerRegistrationLike {
  update(): Promise<unknown>
}

export interface ServiceWorkerContainerLike {
  register(
    scriptURL: string,
    options?: RegistrationOptions,
  ): Promise<ServiceWorkerRegistrationLike>
}

function defaultServiceWorkerContainer(): ServiceWorkerContainerLike | null {
  const container = (globalThis.navigator as { serviceWorker?: ServiceWorkerContainerLike } | undefined)?.serviceWorker
  if (!container || typeof container.register !== 'function') return null
  return container
}

export interface StartDashboardServiceWorkerOptions {
  readonly container?: ServiceWorkerContainerLike | null
}

/**
 * Registers the dashboard service worker and watches `serverBoot` transitions
 * from away (`unreachable | booting | not_ready`) back to `serving` to run
 * `registration.update()` post-deploy.
 *
 * All browser/registration errors are caught and ignored so unsupported
 * environments, private browsing, or `vite serve` dev mode never break boot.
 */
export function startDashboardServiceWorker(
  opts: StartDashboardServiceWorkerOptions = {},
): () => void {
  const container = opts.container === undefined ? defaultServiceWorkerContainer() : opts.container
  if (container === null) return () => {}

  let disposed = false
  let registration: ServiceWorkerRegistrationLike | null = null
  let registering: Promise<ServiceWorkerRegistrationLike | null> | null = null
  let sawServerAway = isServerAway(serverBoot.peek())

  const ensureRegistered = (): Promise<ServiceWorkerRegistrationLike | null> => {
    if (disposed) return Promise.resolve(null)
    if (registration !== null) return Promise.resolve(registration)
    if (registering !== null) return registering

    const attempt = container
      .register(DASHBOARD_WORKER_URL, { scope: DASHBOARD_WORKER_SCOPE })
      .then((reg) => {
        if (registering === attempt) registering = null
        if (!disposed) registration = reg
        return disposed ? null : reg
      })
      .catch(() => {
        if (registering === attempt) registering = null
        return null
      })

    registering = attempt
    return attempt
  }

  void ensureRegistered()

  const unsubscribeBoot = serverBoot.subscribe((boot) => {
    if (disposed) return
    if (isServerAway(boot)) {
      sawServerAway = true
      return
    }
    if (boot?.kind === 'serving' && sawServerAway) {
      sawServerAway = false
      if (registration !== null) {
        void Promise.resolve(registration.update()).catch(() => {})
      } else if (registering !== null) {
        // Initial register() is still in flight; if it fails, retry now that the server is serving.
        void registering.then((reg) => {
          if (!disposed && reg === null) void ensureRegistered()
        })
      } else {
        // Initial registration failed while the server was down/offline.
        void ensureRegistered()
      }
    }
  })

  return () => {
    disposed = true
    unsubscribeBoot()
  }
}
