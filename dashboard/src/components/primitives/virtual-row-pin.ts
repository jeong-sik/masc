import {
  createContext,
  useCallback,
  useContext,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from 'react'
import { html } from '../../lib/html'

export interface VirtualRowPinRegistry {
  /** Pins `rowKey` until the returned release callback is invoked. */
  readonly pin: (rowKey: string) => () => void
}

export interface VirtualRowPinContextValue {
  readonly rowKey: string
  readonly registry: VirtualRowPinRegistry
}

const VirtualRowPinContext = createContext<VirtualRowPinContextValue | null>(null)

/**
 * Token-scoped pin registry for virtualized rows. Descendants (active audio,
 * video, or MIDI players; open lightboxes or preview modals) call
 * `usePinVirtualRow(active)` to keep their row mounted while scrolled off-screen.
 */
export function useVirtualRowPins() {
  const tokensByKeyRef = useRef<Map<string, Set<symbol>>>(new Map())
  const [pinnedKeys, setPinnedKeys] = useState<ReadonlySet<string>>(() => new Set())

  const pin = useCallback((rowKey: string) => {
    const token = Symbol(rowKey)
    const map = tokensByKeyRef.current
    let tokens = map.get(rowKey)
    if (!tokens) {
      tokens = new Set()
      map.set(rowKey, tokens)
    }
    const wasEmpty = tokens.size === 0
    tokens.add(token)
    if (wasEmpty) {
      setPinnedKeys((current) => {
        if (current.has(rowKey)) return current
        const next = new Set(current)
        next.add(rowKey)
        return next
      })
    }
    let released = false
    return () => {
      if (released) return
      released = true
      const currentTokens = map.get(rowKey)
      if (!currentTokens || !currentTokens.delete(token)) return
      if (currentTokens.size === 0) {
        map.delete(rowKey)
        setPinnedKeys((current) => {
          if (!current.has(rowKey)) return current
          const next = new Set(current)
          next.delete(rowKey)
          return next
        })
      }
    }
  }, [])

  const reset = useCallback(() => {
    tokensByKeyRef.current.clear()
    setPinnedKeys((current) => (current.size === 0 ? current : new Set()))
  }, [])

  const registry = useMemo<VirtualRowPinRegistry>(() => ({ pin }), [pin])
  return { pinnedKeys, registry, reset }
}

export function VirtualRowPinProvider({
  rowKey,
  registry,
  children,
}: {
  readonly rowKey: string
  readonly registry: VirtualRowPinRegistry
  readonly children: ReactNode
}) {
  const value = useMemo<VirtualRowPinContextValue>(() => ({ rowKey, registry }), [rowKey, registry])
  return html`<${VirtualRowPinContext.Provider} value=${value}>${children}<//>`
}

/**
 * Captures the enclosing row pin context so imperative React islands mounted
 * via `createIsland` can re-provide it inside their separate React root.
 */
export function useVirtualRowPinContext(): VirtualRowPinContextValue | null {
  return useContext(VirtualRowPinContext)
}

/**
 * Wraps a node rendered inside a standalone `createIsland` root with a
 * captured row pin context so media players and modals inside the island pin
 * their enclosing virtualized row.
 */
export function wrapWithVirtualRowPin(
  context: VirtualRowPinContextValue | null | undefined,
  node: ReactNode,
): ReactNode {
  if (!context) return node
  return html`<${VirtualRowPinContext.Provider} value=${context}>${node}<//>`
}

/**
 * Pins the enclosing virtualized row while `active` is true so scrolling away
 * does not unmount live playback or open modal portals hosted by this row.
 * Safe no-op outside a `<VirtualRowPinProvider>`.
 */
export function usePinVirtualRow(active: boolean): void {
  const ctx = useContext(VirtualRowPinContext)
  useLayoutEffect(() => {
    if (!active || !ctx) return
    return ctx.registry.pin(ctx.rowKey)
  }, [active, ctx])
}
