import { afterAll, expect, vi } from 'vitest'
import { options as preactOptions } from 'preact'
import { html } from './src/lib/html'
import { configure } from '@testing-library/react'
import { toHaveNoViolations } from 'jest-axe'

// Preact's built-in afterPaint scheduler caches `typeof requestAnimationFrame === 'function'`
// at import time and schedules a 35ms fallback setTimeout that calls `cancelAnimationFrame`
// unconditionally. When a test file ends while that timer is still queued, Vitest tears down
// happy-dom and removes globalThis.cancelAnimationFrame before the timer fires, throwing an
// uncaught ReferenceError. Install an equivalent scheduler that guards global rAF/cAF calls
// and cancels pending timers during file teardown.
const pendingAfterPaintCancels = new Set<() => void>()
if (!preactOptions.requestAnimationFrame) {
  preactOptions.requestAnimationFrame = (callback) => {
    let runStarted = false
    let cancelled = false
    let rafId: number | undefined
    let innerTimer: ReturnType<typeof setTimeout> | undefined
    const cancel = () => {
      cancelled = true
      pendingAfterPaintCancels.delete(cancel)
      clearTimeout(fallbackTimer)
      if (innerTimer !== undefined) {
        clearTimeout(innerTimer)
        innerTimer = undefined
      }
      if (rafId !== undefined && typeof globalThis.cancelAnimationFrame === 'function') {
        globalThis.cancelAnimationFrame(rafId)
      }
      rafId = undefined
    }
    const run = () => {
      if (runStarted || cancelled) return
      runStarted = true
      clearTimeout(fallbackTimer)
      if (rafId !== undefined && typeof globalThis.cancelAnimationFrame === 'function') {
        globalThis.cancelAnimationFrame(rafId)
      }
      rafId = undefined
      innerTimer = setTimeout(() => {
        innerTimer = undefined
        pendingAfterPaintCancels.delete(cancel)
        if (!cancelled) callback()
      })
    }
    const fallbackTimer = setTimeout(run, 35)
    pendingAfterPaintCancels.add(cancel)
    if (typeof globalThis.requestAnimationFrame === 'function') {
      rafId = globalThis.requestAnimationFrame(run)
    }
  }
}

afterAll(() => {
  for (const cancel of Array.from(pendingAfterPaintCancels)) {
    cancel()
  }
  pendingAfterPaintCancels.clear()
})

// testing-library polls findBy*/waitFor for 1000ms by default, a budget that
// assumes the render has the machine to itself. Bisecting keeper-detail's
// failure showed a count threshold, not a poisoning file: every 44-file subset
// passed (taken from either end, so no file in the remainder is the cause) and
// the 48-file set failed. Vitest's own per-test limit stays at its 5s default;
// this raises only the poll budget.
configure({ asyncUtilTimeout: 5000 })

// Wire jest-axe's `toHaveNoViolations` matcher into Vitest's `expect`.
// Lets `*.a11y.test.ts` files call `expect(await axe(node)).toHaveNoViolations()`.
expect.extend(toHaveNoViolations)

type StorageLike = Pick<Storage, 'getItem' | 'setItem' | 'removeItem' | 'clear' | 'key' | 'length'>

function hasStorageApi(value: unknown): value is StorageLike {
  return typeof value === 'object'
    && value !== null
    && typeof (value as StorageLike).getItem === 'function'
    && typeof (value as StorageLike).setItem === 'function'
    && typeof (value as StorageLike).removeItem === 'function'
    && typeof (value as StorageLike).clear === 'function'
    && typeof (value as StorageLike).key === 'function'
    && typeof (value as StorageLike).length === 'number'
}

function createMemoryStorage(): Storage {
  const store = new Map<string, string>()
  return {
    getItem(key: string): string | null {
      return store.has(key) ? (store.get(key) ?? null) : null
    },
    setItem(key: string, value: string): void {
      store.set(String(key), String(value))
    },
    removeItem(key: string): void {
      store.delete(String(key))
    },
    clear(): void {
      store.clear()
    },
    key(index: number): string | null {
      return Array.from(store.keys())[index] ?? null
    },
    get length(): number {
      return store.size
    },
  } as Storage
}

function installStorageShim(name: 'localStorage' | 'sessionStorage'): void {
  let activeStorage = hasStorageApi(globalThis[name]) ? globalThis[name] : createMemoryStorage()
  const host = typeof window !== 'undefined' ? window : globalThis
  Object.defineProperty(host, name, {
    configurable: true,
    enumerable: true,
    get: () => activeStorage,
    set: (value: Storage | undefined) => {
      activeStorage = value === undefined
        ? undefined
        : (hasStorageApi(value) ? value : createMemoryStorage())
    },
  })
}

installStorageShim('localStorage')
installStorageShim('sessionStorage')

// Mock all lucide-preact icons to a lightweight span to avoid happy-dom timeout issues.
// Uses a Proxy to avoid ESM frozen descriptor collisions across parallel test workers.
vi.mock('lucide-react', async (importOriginal) => {
  const actual = await importOriginal<typeof import('lucide-react')>()
  const iconCache = new Map<string, unknown>()

  const mockIcon = (key: string) =>
    ({ size, className, ...props }: any) =>
      html`<span data-icon=${key} width=${size} height=${size} className=${className} ...${props}></span>`

  return new Proxy(actual, {
    get(target, prop: string) {
      if (prop === '__esModule' || prop === 'createLucideIcon' || prop === 'default') {
        return target[prop as keyof typeof target]
      }
      const val = target[prop as keyof typeof target]
      if (typeof val !== 'function') return val
      if (!iconCache.has(prop)) iconCache.set(prop, mockIcon(prop))
      return iconCache.get(prop)
    },
  })
})

// Block real network requests in tests. Tests that intentionally need
// fetch must install an explicit mock (vi.fn() or msw).
vi.stubGlobal(
  'fetch',
  vi.fn((input: RequestInfo | URL, _init?: RequestInit) => {
    const url = typeof input === 'string' ? input : input.toString()
    throw new Error(
      `Real network request blocked in tests: ${url}\n` +
        `If this test intentionally uses fetch, mock it with vi.fn() or msw.`
    )
  })
)