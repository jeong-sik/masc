import { h } from './html'
import type { ComponentType, ReactElement } from 'react'

/** The code of a component did not arrive: a newer dashboard has replaced its file, or the server gave no answer. */
export class CodeLoadError extends Error {
  constructor(cause: unknown) {
    super(cause instanceof Error ? cause.message : String(cause), { cause })
  }
}

/** A stylesheet of the build. Any other belongs to the code that put it on the page, and takes it off again. */
const isOfBuild = ({ rel, href }: HTMLLinkElement): boolean =>
  rel === 'stylesheet' && href.startsWith(new URL(import.meta.env.BASE_URL, location.origin).href)

/**
 * The loads under way, each with the stylesheets that did not arrive meanwhile. Vite puts each `<link>` once in the life
 * of a page and passes it by after that, so a component that is loaded again would come without its looks.
 */
const loadsUnderWay = new Set<Set<HTMLLinkElement>>()
const loadedBuildLinks = new WeakSet<HTMLLinkElement>()
if (typeof document !== 'undefined') {
  document.addEventListener('load', ({ target }) => {
    if (!(target instanceof HTMLLinkElement) || !isOfBuild(target)) return
    loadedBuildLinks.add(target)
  }, true)
  document.addEventListener('error', ({ target }) => {
    if (!(target instanceof HTMLLinkElement) || !isOfBuild(target)) return
    loadedBuildLinks.delete(target)
    for (const missing of loadsUnderWay) missing.add(target)
  }, true)
}

/** Asks for a stylesheet again: a link that is put on the page once more is loaded once more. */
const askAgain = (link: HTMLLinkElement): Promise<void> => new Promise((settled) => {
  link.addEventListener('load', () => settled(), { once: true })
  link.addEventListener('error', () => settled(), { once: true })
  const place = document.createComment('')
  link.replaceWith(place)
  place.replaceWith(link)
})

export interface StylesheetRetryTracker {
  readonly run: <T>(load: () => Promise<T>) => Promise<T>
  readonly clear: () => void
}

/**
 * Tracks build stylesheets that failed to load during a dynamic import and re-requests
 * them before retrying, working around Vite's preload `seen[dep] = true` cache.
 */
export function createStylesheetRetryTracker(): StylesheetRetryTracker {
  const missing = new Set<HTMLLinkElement>()
  return {
    async run<T>(load: () => Promise<T>): Promise<T> {
      const asked = [...missing].filter((link) => link.isConnected && !loadedBuildLinks.has(link))
      missing.clear()
      loadsUnderWay.add(missing)
      try {
        if (asked.length > 0) await Promise.all(asked.map(askAgain))
        const still = asked.find((link) => missing.has(link))
        if (still) throw new Error(`${still.href} did not load`)
        const result = await load()
        missing.clear()
        return result
      } finally {
        loadsUnderWay.delete(missing)
      }
    },
    clear() {
      missing.clear()
    },
  }
}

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
function whenLoadFailureShown(error: unknown, forget: () => void): () => void {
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
  /** The stylesheets that did not arrive when this component was last loaded. */
  const stylesheets = createStylesheetRetryTracker()

  const load = (): Promise<ComponentType<P>> => stylesheets.run(loader)

  const forgetRenderFailure = () => {
    renderFailure?.stopWaiting()
    renderFailure = null
  }

  const ensureLoad = (forRender: boolean): Promise<void> => {
    if (resolved !== null) return Promise.resolve()
    if (forRender) wantRenderError = true
    if (pending === null) {
      forgetRenderFailure()
      const run = load().then(
        (comp) => {
          resolved = comp
          if (pending === run) {
            pending = null
            wantRenderError = false
          }
        },
        (cause: unknown) => {
          const error = new CodeLoadError(cause)
          if (pending === run) {
            const shouldRecord = wantRenderError
            pending = null
            wantRenderError = false
            if (shouldRecord) {
              renderFailure = { error, stopWaiting: whenLoadFailureShown(error, forgetRenderFailure) }
            }
          }
          throw error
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
