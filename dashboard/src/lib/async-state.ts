// One read's data, loading flag and error in a single signal, with the request
// that is out.

import { signal, type Signal } from '@preact/signals-react'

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

function toErrorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error)
}

export function isAbortError(error: unknown): boolean {
  // Fetch/AbortController abort errors surface with the name AbortError.
  // Detect by name so aborts are never misreported as real failures
  // regardless of the thrown value's hierarchy.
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
