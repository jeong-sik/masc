/**
 * Priority-layered keyboard shortcut dispatcher (`src/core/shortcut-dispatcher.ts`).
 *
 * Enforces deterministic `keydown` ownership across the dashboard:
 *
 *   Korean IME composition (`isComposing` / `keyCode === 229`) — never swallowed by any layer
 *   > modal / dialog (`'modal'`)
 *   > xterm PTY / terminal capture (`'terminal'` + `.xterm` / `.fc-pty` / `[data-shortcut-terminal="true"]`)
 *   > editable input (`INPUT` / `TEXTAREA` / `SELECT` / `[contenteditable]`, unless explicitly opted in)
 *   > workspace (`'workspace'`)
 *   > global (`'global'`)
 *
 * Within each layer, handlers execute in LIFO order (most recently registered first) so stacked
 * modals, popovers, and drawers naturally take precedence over underlying surfaces.
 *
 * A single `window` bubble-phase `keydown` listener is attached lazily while at least one
 * handler is registered and removed as soon as the final handler disposes (zero listener leaks).
 */

import { useEffect, useRef } from 'react'
import { isEditableTarget, isImeComposing } from '../lib/keyboard'
import { hasOpenModalDialog, openModalDialogs } from '../lib/list-keyboard-shortcuts'

export type ShortcutLayer = 'modal' | 'terminal' | 'workspace' | 'global'

/** Authoritative dispatch order from highest priority (`modal`) to lowest (`global`). */
export const SHORTCUT_LAYER_ORDER: readonly ShortcutLayer[] = Object.freeze([
  'modal',
  'terminal',
  'workspace',
  'global',
])

/** DOM surfaces that own terminal / PTY keyboard input (xterm.js & Firecracker VM console). */
export const TERMINAL_CAPTURE_SELECTOR = '.xterm, .fc-pty, [data-shortcut-terminal="true"]'

/** True when a keyboard event originated inside a terminal / PTY capture surface. */
export function isTerminalCaptureTarget(target: EventTarget | null): boolean {
  return target instanceof Element && target.closest(TERMINAL_CAPTURE_SELECTOR) !== null
}

/** True when a keyboard event originated inside a text-editable control or `contenteditable` subtree. */
export function isEditableShortcutTarget(target: EventTarget | null): boolean {
  if (isEditableTarget(target)) return true
  if (!(target instanceof Element)) return false
  return target.closest('[contenteditable]:not([contenteditable="false"])') !== null
}

/**
 * Return `true` (or call `event.preventDefault()`) to claim the event and stop lower-priority
 * handlers in the dispatcher from running. Returning `false` or `undefined` without calling
 * `preventDefault()` lets subsequent handlers inspect the event.
 */
export type ShortcutHandler = (event: KeyboardEvent) => boolean | void

export interface ShortcutHandlerOptions {
  /** Optional debug identifier for diagnostics and regression tests. */
  readonly id?: string
  /**
   * Allow this handler to run when `event.target` is an editable control (`input`, `textarea`,
   * `select`, or `contenteditable`).
   *
   * Defaults to `false` (except `'terminal'` layer when the target is inside a terminal capture
   * container such as xterm's helper `<textarea>`). Active IME composition (`isComposing` or
   * `keyCode === 229`) is ALWAYS protected and never dispatched to any layer.
   */
  readonly allowInEditable?: boolean | ((event: KeyboardEvent) => boolean)
  /**
   * Allow a non-modal handler (`'terminal'`, `'workspace'`, or `'global'`) to run while
   * `hasOpenModalDialog()` is true (e.g. `Cmd/Ctrl+K` toggling an open Command Palette).
   *
   * Defaults to `false`. Ignored on `'modal'` (which always runs while modals are open unless
   * `excludeModalElement` detects another open modal).
   */
  readonly allowWhenModalOpen?: boolean | ((event: KeyboardEvent) => boolean)
  /**
   * Allow a `'workspace'` or `'global'` handler to run while `isTerminalCaptureTarget(event.target)`
   * is true. Defaults to `false` so terminal keystrokes (including `Ctrl+K`, `Escape`, and single
   * keys) never leak into workspace or global shell shortcuts.
   */
  readonly allowInTerminal?: boolean
  /**
   * For `'modal'` handlers: returns this modal's own root element to advertise ownership to
   * higher-stacked modals and yield to unregistered foreign modal dialogs (such as a bare
   * `<dialog open>`), while letting the handler coordinate sibling registered modals itself
   * (e.g. `DialogOverlay`'s nested `topModal()` stack).
   */
  readonly modalElement?: () => Element | null
  /**
   * For `'modal'` handlers: returns this modal's own root element so the dispatcher advertises
   * ownership to higher-stacked modals AND automatically yields whenever a higher-stacked
   * registered modal or an unregistered foreground modal (`[role="dialog"][aria-modal="true"]`
   * or `dialog[open]`) is present in the document. Lower-stacked registered modals beneath this
   * entry never block it.
   */
  readonly excludeModalElement?: () => Element | null
  /**
   * Whether the handler is active. In `useShortcutHandler`, `false` skips registration completely.
   * Defaults to `true`.
   */
  readonly enabled?: boolean
}

interface RegisteredEntry {
  readonly layer: ShortcutLayer
  readonly id: string | undefined
  handler: ShortcutHandler
  allowInEditable: boolean | ((event: KeyboardEvent) => boolean) | undefined
  allowWhenModalOpen: boolean | ((event: KeyboardEvent) => boolean) | undefined
  allowInTerminal: boolean
  modalElement: (() => Element | null) | undefined
  excludeModalElement: (() => Element | null) | undefined
  enabled: boolean
  disposed: boolean
}

const layerBuckets: Record<ShortcutLayer, RegisteredEntry[]> = {
  modal: [],
  terminal: [],
  workspace: [],
  global: [],
}

let listenerAttached = false

function totalRegisteredCount(): number {
  return (
    layerBuckets.modal.length
    + layerBuckets.terminal.length
    + layerBuckets.workspace.length
    + layerBuckets.global.length
  )
}

function evaluateGuard(
  guard: boolean | ((event: KeyboardEvent) => boolean) | undefined,
  event: KeyboardEvent,
): boolean {
  if (typeof guard === 'function') return guard(event)
  return guard === true
}

function ownedModalElement(entry: RegisteredEntry): Element | null {
  return entry.modalElement?.() ?? entry.excludeModalElement?.() ?? null
}

function hasForeignBlockingModal(
  entry: RegisteredEntry,
  modalStack: readonly RegisteredEntry[],
): boolean {
  const checkHigherRegistered = entry.excludeModalElement !== undefined
  const checkUnregistered = checkHigherRegistered || entry.modalElement !== undefined
  if (!checkUnregistered) return false

  const open = openModalDialogs()
  if (open.length === 0) return false

  const own = ownedModalElement(entry)
  const selfIndex = modalStack.indexOf(entry)
  const lowerOwned = new Set<Element>()
  const allOwned = new Set<Element>()

  for (let j = 0; j < modalStack.length; j += 1) {
    const other = modalStack[j]!
    if (other === entry || other.disposed || !other.enabled) continue
    const el = ownedModalElement(other)
    if (el === null) continue
    allOwned.add(el)
    // Earlier-registered modals sit beneath `entry`, unless `own` contains `el`
    // (a child modal mounted in the same commit registers its effect before its parent).
    if (selfIndex >= 0 && j < selfIndex && !(own !== null && own.contains(el))) {
      lowerOwned.add(el)
    }
  }

  for (const el of open) {
    if (el === own) continue
    if (own !== null && el.contains(own)) continue
    if (checkHigherRegistered) {
      if (!lowerOwned.has(el)) return true
    } else if (!allOwned.has(el)) {
      return true
    }
  }

  return false
}

function shouldInvokeEntry(
  entry: RegisteredEntry,
  event: KeyboardEvent,
  inTerminal: boolean,
  inEditable: boolean,
  modalStack: readonly RegisteredEntry[],
): boolean {
  if (entry.disposed || !entry.enabled) return false

  if (entry.layer === 'modal') {
    if (hasForeignBlockingModal(entry, modalStack)) return false
  } else {
    if (hasOpenModalDialog() && !evaluateGuard(entry.allowWhenModalOpen, event)) {
      return false
    }
  }

  if ((entry.layer === 'workspace' || entry.layer === 'global') && inTerminal && !entry.allowInTerminal) {
    return false
  }

  if (inEditable) {
    if (entry.allowInEditable !== undefined) {
      if (!evaluateGuard(entry.allowInEditable, event)) return false
    } else if (!(entry.layer === 'terminal' && inTerminal)) {
      return false
    }
  }

  return true
}

function dispatchKeyDown(event: KeyboardEvent): void {
  // Never steal already-handled keys or active Korean/CJK IME composition (including Enter & Escape).
  if (event.defaultPrevented || isImeComposing(event)) return

  const inTerminal = isTerminalCaptureTarget(event.target)
  const inEditable = isEditableShortcutTarget(event.target)

  // Snapshot entries in strict layer priority order (LIFO within each layer) so synchronous
  // mount/unmount mutations inside a handler never corrupt traversal or double-fire.
  const modalStack = layerBuckets.modal.slice()
  const snapshot: RegisteredEntry[] = []
  for (const layer of SHORTCUT_LAYER_ORDER) {
    const bucket = layerBuckets[layer]
    for (let i = bucket.length - 1; i >= 0; i -= 1) {
      snapshot.push(bucket[i]!)
    }
  }

  for (const entry of snapshot) {
    if (event.defaultPrevented) return
    if (!shouldInvokeEntry(entry, event, inTerminal, inEditable, modalStack)) continue
    const handled = entry.handler(event)
    if (handled === true || event.defaultPrevented) return
  }
}

function attachWindowListenerIfNeeded(): void {
  if (listenerAttached || typeof window === 'undefined') return
  window.addEventListener('keydown', dispatchKeyDown)
  listenerAttached = true
}

function detachWindowListenerIfEmpty(): void {
  if (!listenerAttached || totalRegisteredCount() > 0 || typeof window === 'undefined') return
  window.removeEventListener('keydown', dispatchKeyDown)
  listenerAttached = false
}

/**
 * Registers a keyboard shortcut handler on the given priority layer and returns a dispose
 * callback. Safe to invoke idempotently on cleanup.
 */
export function registerShortcutLayer(
  layer: ShortcutLayer,
  handler: ShortcutHandler,
  options?: ShortcutHandlerOptions,
): () => void {
  const entry: RegisteredEntry = {
    layer,
    id: options?.id,
    handler,
    allowInEditable: options?.allowInEditable,
    allowWhenModalOpen: options?.allowWhenModalOpen,
    allowInTerminal: options?.allowInTerminal === true,
    modalElement: options?.modalElement,
    excludeModalElement: options?.excludeModalElement,
    enabled: options?.enabled ?? true,
    disposed: false,
  }

  layerBuckets[layer].push(entry)
  attachWindowListenerIfNeeded()

  return () => {
    if (entry.disposed) return
    entry.disposed = true
    const bucket = layerBuckets[layer]
    const index = bucket.indexOf(entry)
    if (index >= 0) bucket.splice(index, 1)
    detachWindowListenerIfEmpty()
  }
}

/**
 * React hook registering a priority-layered shortcut handler with automatic unmount disposal.
 *
 * Updates the latest `handler` and option predicates via ref without re-registering, preserving
 * stable LIFO stacking order across parent re-renders (critical for nested modals and drawers).
 */
export function useShortcutHandler(
  layer: ShortcutLayer,
  handler: ShortcutHandler,
  options?: ShortcutHandlerOptions,
): void {
  const enabled = options?.enabled ?? true
  const id = options?.id
  const allowInTerminal = options?.allowInTerminal === true

  const latestRef = useRef({
    handler,
    allowInEditable: options?.allowInEditable,
    allowWhenModalOpen: options?.allowWhenModalOpen,
    modalElement: options?.modalElement,
    excludeModalElement: options?.excludeModalElement,
  })
  latestRef.current = {
    handler,
    allowInEditable: options?.allowInEditable,
    allowWhenModalOpen: options?.allowWhenModalOpen,
    modalElement: options?.modalElement,
    excludeModalElement: options?.excludeModalElement,
  }

  useEffect(() => {
    if (!enabled) return undefined
    const allowInEditableOption = latestRef.current.allowInEditable !== undefined
      ? (event: KeyboardEvent) => evaluateGuard(latestRef.current.allowInEditable, event)
      : undefined
    const allowWhenModalOpenOption = latestRef.current.allowWhenModalOpen !== undefined
      ? (event: KeyboardEvent) => evaluateGuard(latestRef.current.allowWhenModalOpen, event)
      : undefined
    const modalElementOption = latestRef.current.modalElement !== undefined
      ? () => latestRef.current.modalElement?.() ?? null
      : undefined
    const excludeModalElementOption = latestRef.current.excludeModalElement !== undefined
      ? () => latestRef.current.excludeModalElement?.() ?? null
      : undefined

    return registerShortcutLayer(layer, (event) => latestRef.current.handler(event), {
      id,
      allowInEditable: allowInEditableOption,
      allowWhenModalOpen: allowWhenModalOpenOption,
      allowInTerminal,
      modalElement: modalElementOption,
      excludeModalElement: excludeModalElementOption,
    })
  }, [
    layer,
    enabled,
    id,
    allowInTerminal,
    options?.allowInEditable !== undefined,
    options?.allowWhenModalOpen !== undefined,
    options?.modalElement !== undefined,
    options?.excludeModalElement !== undefined,
  ])
}

/** Number of currently active shortcut handlers across all layers (diagnostics / leak tests). */
export function activeShortcutHandlerCount(): number {
  return totalRegisteredCount()
}

/** Snapshot of registered layer ids in exact dispatch priority order (diagnostics / tests). */
export function registeredShortcutLayers(): readonly { readonly layer: ShortcutLayer; readonly id: string | undefined }[] {
  const out: { readonly layer: ShortcutLayer; readonly id: string | undefined }[] = []
  for (const layer of SHORTCUT_LAYER_ORDER) {
    const bucket = layerBuckets[layer]
    for (let i = bucket.length - 1; i >= 0; i -= 1) {
      const entry = bucket[i]!
      out.push({ layer: entry.layer, id: entry.id })
    }
  }
  return out
}

/** Test-only cleanup resetting all registered handlers and detaching the window listener. */
export function resetShortcutDispatcherForTests(): void {
  for (const layer of SHORTCUT_LAYER_ORDER) {
    for (const entry of layerBuckets[layer]) {
      entry.disposed = true
    }
    layerBuckets[layer].length = 0
  }
  detachWindowListenerIfEmpty()
}
