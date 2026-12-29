import { useEffect, useState } from 'react'
import { recipes } from '../recipes/catalog'

interface Progress {
  readonly solved: ReadonlySet<string>
  readonly local: boolean
}

const known = new Set(recipes.map(r => r.id))

function read(key: string | null): Progress {
  if (key) {
    try {
      const raw = window.localStorage.getItem(key)
      const ids: unknown = raw ? JSON.parse(raw) : []
      if (Array.isArray(ids)) return { solved: new Set(ids.filter(id => known.has(id))), local: true }
    } catch {
      // Storage may be unavailable. The learner can keep working.
    }
  }
  return { solved: new Set(), local: false }
}

/** The caller keys the screen by workspace and account. Keep only solved
 * case numbers, never a choice, recipient or draft. */
export function useProgress(key: string | null) {
  const [progress, set] = useState(() => read(key))
  useEffect(() => {
    if (!key) return
    const sync = (e: StorageEvent) => {
      if (e.key === key || e.key === null) set(read(key))
    }
    window.addEventListener('storage', sync)
    return () => window.removeEventListener('storage', sync)
  }, [key])
  const change = (id: string | null) => {
    const solved = id ? new Set([...read(key).solved, ...progress.solved, id]) : new Set<string>()
    if (key) {
      try {
        if (id) window.localStorage.setItem(key, JSON.stringify([...solved]))
        else window.localStorage.removeItem(key)
        set({ solved, local: true })
        return
      } catch {
        // Never claim a browser write succeeded after a quota or permission error.
      }
    }
    set({ solved, local: false })
  }
  return { ...progress, complete: (id: string) => change(id), reset: () => change(null) }
}
