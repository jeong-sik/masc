/** Test signals sent from a webhook card on the rack: one press arms the button, the next one sends. */

import { useCallback, useEffect, useLayoutEffect, useRef, useState, type RefObject } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { pushShellToast } from '../../shell/shell-state'
import {
  pokeInboundWebhook,
  pokeReceiptLabel,
  signalTransportForBinding,
  webhookSelectionKey,
  type WebhookBindingInventory,
  type WebhookDeclarationInventory,
} from '../runtime/addon-webhooks'
import { useEpochAdvance } from './patchbay-webhook-inventory'

export interface CanvasPoke {
  /** The binding a signal is on its way to, as `installation:binding`. */
  readonly busyKey: string | null
  /** The binding whose button one more press sends. */
  readonly armedKey: string | null
  /** `clickCount` is the click's `detail`: the second click of a double click is the same press. */
  readonly press: (
    decl: WebhookDeclarationInventory,
    binding: WebhookBindingInventory,
    clickCount: number,
    button: HTMLButtonElement,
  ) => void
  readonly disarm: (pokeKey: string) => void
}

export interface CanvasPokeInput {
  readonly declarations: readonly WebhookDeclarationInventory[]
  /** The reader may change webhooks on the rack as it stands. */
  readonly canMutate: boolean
  /** A preset or a walkthrough is chosen. It may not be on the rack yet. */
  readonly sandboxed: boolean
  readonly epoch: number
  readonly mountedRef: RefObject<boolean>
  /** The server took a signal: the cables it rang are worth reading again. */
  readonly onDelivered: () => void
}

export function useCanvasPoke(input: CanvasPokeInput): CanvasPoke {
  const { declarations, canMutate, sandboxed, epoch, mountedRef, onDelivered } = input
  const [busyKey, setBusyKey] = useState<string | null>(null)
  const [armed, setArmed] = useState<{
    readonly key: string
    readonly source: string
    readonly button: HTMLButtonElement
  } | null>(null)
  // Removing a focused control need not fire blur. A refresh can also
  // reuse that control for a different output under the same binding ID.
  useLayoutEffect(() => {
    if (armed && (!armed.button.isConnected || armed.button.disabled
      || !declarations.some((decl) => webhookSelectionKey(decl) === armed.source))) setArmed(null)
  })
  // Each signal has a number. An answer to an older one, or to one given up, changes nothing.
  const generationRef = useRef(0)
  const inFlightRef = useRef(false)

  const giveUp = useCallback(() => {
    generationRef.current += 1
    inFlightRef.current = false
    setBusyKey(null)
    setArmed(null)
  }, [])
  useEpochAdvance(epoch, giveUp)
  useEffect(() => {
    if (!canMutate) giveUp()
  }, [canMutate, giveUp])
  useEffect(() => () => {
    generationRef.current += 1
    inFlightRef.current = false
  }, [])

  const send = async (decl: WebhookDeclarationInventory, binding: WebhookBindingInventory) => {
    if (!canMutate || sandboxed || !decl.enabled || !decl.operatorAuthority) return
    if (binding.direction !== 'inbound' || binding.credentialStatus !== 'ready' || !binding.canProvision) return
    if (inFlightRef.current) return
    inFlightRef.current = true
    const startEpoch = currentSessionEpoch()
    const generation = ++generationRef.current
    setBusyKey(`${decl.installationId}:${binding.id}`)
    try {
      const res = await pokeInboundWebhook({
        expectedSourceRevision: decl.sourceRevision,
        installationId: decl.installationId,
        bindingId: binding.id,
        payload: { trigger_kind: signalTransportForBinding(binding)?.id ?? binding.port, source: 'patchbay_canvas' },
      })
      if (!mountedRef.current || generationRef.current !== generation || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        pushShellToast(`${binding.id} 테스트 신호 전송 실패 · ${res.error.message}`, 'error')
        return
      }
      pushShellToast(`${decl.installationId}/${binding.id} (out.${binding.port}) · ${pokeReceiptLabel(res.value)} · ${res.value.eventId}`, 'success')
      onDelivered()
    } finally {
      if (generationRef.current === generation) {
        inFlightRef.current = false
        if (mountedRef.current) setBusyKey(null)
      }
    }
  }

  return {
    busyKey,
    armedKey: armed?.key ?? null,
    // A test signal reaches the active patch and can start a Keeper's work, so
    // the first press of a poke button only arms it and the second one sends.
    press: (decl, binding, clickCount, button) => {
      if (clickCount > 1) return
      const key = `${decl.installationId}:${binding.id}`
      const source = webhookSelectionKey(decl)
      if (armed?.key !== key || armed.source !== source || armed.button !== button) {
        setArmed({ key, source, button })
        return
      }
      setArmed(null)
      void send(decl, binding)
    },
    disarm: (pokeKey) => setArmed((current) => (current?.key === pokeKey ? null : current)),
  }
}
