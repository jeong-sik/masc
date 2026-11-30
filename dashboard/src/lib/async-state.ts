// Async state management — eliminates the 3-signal pattern (data/loading/error)
// scattered across 22+ dashboard components.
//
// Before: const data = signal<T | null>(null)
//         const loading = signal(false)
//         const error = signal<string | null>(null)
//         let request: Promise<void> | null = null
//
// After:  const resource = createAsyncResource<T>()

import { signal, type Signal } from '@preact/signals'

// ── Discriminated union ──

type Idle = { readonly status: 'idle' }
type Loading = { readonly status: 'loading' }
type Loaded<T> = { readonly status: 'loaded'; readonly data: T }
type Failed = { readonly status: 'error'; readonly message: string }

export type AsyncState<T> = Idle | Loading | Loaded<T> | Failed

// ── Constructors ──

export const idle: Idle = { status: 'idle' }
export const loading: Loading = { status: 'loading' }
export function loaded<T>(data: T): Loaded<T> { return { status: 'loaded', data } }
export function failed(message: string): Failed { return { status: 'error', message } }

// ── Type guards ──

export function isLoaded<T>(state: AsyncState<T>): state is Loaded<T> {
  return state.status === 'loaded'
}

export function isLoading<T>(state: AsyncState<T>): state is Loading {
  return state.status === 'loading'
}

export function isFailed<T>(state: AsyncState<T>): state is Failed {
  return state.status === 'error'
}

// ── Data extraction (returns undefined for non-loaded states) ──

export function getData<T>(state: AsyncState<T>): T | undefined {
  return state.status === 'loaded' ? state.data : undefined
}

// ── Managed async resource ──
//
// Bundles a signal holding AsyncState<T> with request deduplication.
// Replaces the manual `let request: Promise<void> | null` pattern.

export interface AsyncResource<T> {
  readonly state: Signal<AsyncState<T>>
  readError(): unknown | null
  load(fn: () => Promise<T>): Promise<void>
  setLoaded(data: T): void
  reset(): void
}

interface ManagedAsyncState<T> {
  readonly data: T | null
  readonly loading: boolean
  readonly error: string | null
}

export interface ManagedAsyncResource<T> {
  readonly state: Signal<ManagedAsyncState<T>>
  readError(): unknown | null
  load(fn: (signal: AbortSignal, previous: T | null) => Promise<T>): Promise<T | undefined>
  cancel(): void
  reset(nextData?: T | null): void
}

export function createAsyncResource<T>(): AsyncResource<T> {
  const state = signal<AsyncState<T>>(idle)
  let inflight: Promise<void> | null = null
  let generation = 0
  let readFailure: unknown | null = null

  return {
    state,
    readError: () => readFailure,

    load(fn: () => Promise<T>): Promise<void> {
      if (inflight) return inflight

      const gen = ++generation
      readFailure = null
      state.value = loading

      let promise: Promise<T>
      try {
        promise = fn()
      } catch (e) {
        if (gen === generation) {
          readFailure = e
          state.value = failed(toErrorMessage(e))
        }
        return Promise.resolve()
      }

      inflight = promise
        .then(data => {
          if (gen === generation) state.value = loaded(data)
        })
        .catch(e => {
          if (gen === generation) {
            readFailure = e
            state.value = failed(toErrorMessage(e))
          }
        })
        .finally(() => {
          if (gen === generation) inflight = null
        })

      return inflight
    },

    setLoaded(data: T): void {
      ++generation
      readFailure = null
      state.value = loaded(data)
      inflight = null
    },

    reset(): void {
      ++generation
      readFailure = null
      state.value = idle
      inflight = null
    },
  }
}

function toErrorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error)
}

export function isAbortError(error: unknown): boolean {
  // Fetch/AbortController abort errors surface as DOMExceptions, which in
  // browsers do not extend Error. Detect by name so aborts are never
  // misreported as real failures regardless of the runtime's hierarchy.
  return (
    typeof error === 'object'
    && error !== null
    && 'name' in error
    && (error as { name: unknown }).name === 'AbortError'
  )
}

export function createManagedAsyncResource<T>(initialData: T | null = null): ManagedAsyncResource<T> {
  const state = signal<ManagedAsyncState<T>>({
    data: initialData,
    loading: false,
    error: null,
  })
  let inflight: Promise<T | undefined> | null = null
  let generation = 0
  let controller: AbortController | null = null
  let readFailure: unknown | null = null

  return {
    state,
    readError: () => readFailure,

    load(fn: (signal: AbortSignal, previous: T | null) => Promise<T>): Promise<T | undefined> {
      const previous = state.value.data
      const gen = ++generation
      readFailure = null
      controller?.abort()
      const requestController = new AbortController()
      controller = requestController
      state.value = {
        data: previous,
        loading: true,
        error: null,
      }

      let promise: Promise<T>
      try {
        promise = fn(requestController.signal, previous)
      } catch (error) {
        if (gen !== generation || requestController.signal.aborted) return Promise.resolve(undefined)
        controller = null
        if (isAbortError(error)) {
          state.value = {
            data: previous,
            loading: false,
            error: null,
          }
          return Promise.resolve(undefined)
        }
        readFailure = error
        state.value = {
          data: previous,
          loading: false,
          error: toErrorMessage(error),
        }
        return Promise.resolve(undefined)
      }

      inflight = promise
        .then((data) => {
          if (gen !== generation || requestController.signal.aborted) return undefined
          state.value = {
            data,
            loading: false,
            error: null,
          }
          return data
        })
        .catch((error) => {
          if (gen !== generation || requestController.signal.aborted) return undefined
          if (isAbortError(error)) {
            state.value = {
              data: previous,
              loading: false,
              error: null,
            }
            return undefined
          }
          readFailure = error
          state.value = {
            data: previous,
            loading: false,
            error: toErrorMessage(error),
          }
          return undefined
        })
        .finally(() => {
          if (gen === generation && controller === requestController) {
            inflight = null
            controller = null
          }
        })

      return inflight
    },

    cancel(): void {
      ++generation
      controller?.abort()
      controller = null
      inflight = null
      state.value = {
        ...state.value,
        loading: false,
      }
    },

    reset(nextData: T | null = null): void {
      ++generation
      readFailure = null
      controller?.abort()
      controller = null
      inflight = null
      state.value = {
        data: nextData,
        loading: false,
        error: null,
      }
    },
  }
}
