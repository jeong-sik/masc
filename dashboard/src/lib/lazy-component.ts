import { h } from './html'
import type { ComponentType, ReactElement } from 'react'

export interface PreloadableLazy<P extends object> {
  readonly Component: ComponentType<P>
  readonly preload: () => Promise<void>
}

/** Failed loads that a render still throws and no error boundary has shown yet. */
const unshownFailures = new Set<{ readonly error: unknown; readonly forget: () => void }>()

/**
 * Keeps a failed load failed until an error boundary shows `error`, then calls
 * `forget`, which lets the next render load again. Returns how to stop waiting.
 *
 * A failure cannot be forgotten as it is thrown. React may render a component
 * more than once before it shows anything, and after an error it renders once
 * more by itself: a render that found the failure already forgotten would start
 * a new load, and the error would never reach a boundary.
 */
export function whenLoadFailureShown(error: unknown, forget: () => void): () => void {
  const failure = { error, forget }
  unshownFailures.add(failure)
  return () => { unshownFailures.delete(failure) }
}

/** Called by the error boundary that shows `error`, once it is on screen. */
export function loadFailureShown(error: unknown): void {
  for (const failure of [...unshownFailures]) {
    if (failure.error !== error) continue
    unshownFailures.delete(failure)
    failure.forget()
  }
}

/**
 * Suspense-compatible lazy component with synchronous fast-path once preloaded
 * and transient-error recovery (unlike `React.lazy()`, a failed
 * background preload or chunk load clears its pending flight so retries succeed).
 * A load that failed for a render is tried again once the error boundary above
 * has shown the failure (`loadFailureShown`), or when `preload()` is called.
 */
export function createPreloadableLazy<P extends object>(
  loader: () => Promise<ComponentType<P>>,
): PreloadableLazy<P> {
  let resolved: ComponentType<P> | null = null
  let pending: Promise<void> | null = null
  let wantRenderError = false
  let renderFailure: { readonly error: unknown; readonly stopWaiting: () => void } | null = null

  const forgetRenderFailure = () => {
    renderFailure?.stopWaiting()
    renderFailure = null
  }

  const ensureLoad = (forRender: boolean): Promise<void> => {
    if (resolved !== null) return Promise.resolve()
    if (forRender) wantRenderError = true
    if (pending === null) {
      forgetRenderFailure()
      const run = loader().then(
        (comp) => {
          resolved = comp
          if (pending === run) {
            pending = null
            wantRenderError = false
          }
        },
        (err: unknown) => {
          if (pending === run) {
            const shouldRecord = wantRenderError
            pending = null
            wantRenderError = false
            if (shouldRecord) {
              renderFailure = { error: err, stopWaiting: whenLoadFailureShown(err, forgetRenderFailure) }
            }
          }
          throw err
        },
      )
      pending = run
    }
    return pending
  }

  function PreloadableLazyComponent(props: P): ReactElement {
    if (resolved !== null) return h(resolved, props)
    if (renderFailure !== null) throw renderFailure.error
    throw ensureLoad(true)
  }
  PreloadableLazyComponent.displayName = 'PreloadableLazy'

  return {
    Component: PreloadableLazyComponent,
    preload: () => ensureLoad(false),
  }
}
