/** The workspace's webhook declarations as the rack reads them, and the drawer that manages them. */

import { useCallback, useEffect, useMemo, useRef, useState, type RefObject } from 'react'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import type { PatchbayPractice, PatchbayTriggersRequest } from '../../routes/paths'
import {
  fetchLaneAddonWebhooks,
  isDynamicWebhookPackage,
  type WebhookDeclarationInventory,
  type WebhookInventoryPayload,
  type WebhookInventoryRead,
} from '../runtime/addon-webhooks'
import { addonKey } from './patchbay-rack-helpers'
import { defaultPatchbayTransport, type PatchbayTransport } from '../../patchbay/patchbay-relay'
import type { PatchbayWebhooksDrawerTab } from './patchbay-webhooks-drawer'

/** Calls `onAdvance` once for each session change, as it happens and not at the next render. */
export function useEpochAdvance(epoch: number, onAdvance: () => void): void {
  const latest = useRef(onAdvance)
  latest.current = onAdvance
  const lastEpochRef = useRef(epoch)
  useEffect(() => {
    const advance = (nextEpoch: number) => {
      if (lastEpochRef.current === nextEpoch) return
      lastEpochRef.current = nextEpoch
      latest.current()
    }
    advance(epoch)
    return sessionEpoch.subscribe(advance)
  }, [epoch])
}

/** What the webhook button counts. */
interface WebhookCounts {
  readonly bindings: number
  /** Bindings that cannot carry a signal: no key ready, or an installation with no authority. */
  readonly unready: number
}

function countWebhooks(declarations: readonly WebhookDeclarationInventory[]): WebhookCounts {
  let bindings = 0
  let unready = 0
  for (const d of declarations) {
    if (!isDynamicWebhookPackage(d.packageId) && d.bindings.length === 0) continue
    bindings += d.bindings.length
    if (!d.operatorAuthority) unready += Math.max(1, d.bindings.length)
    else unready += d.bindings.filter((b) => b.credentialStatus !== 'ready').length
  }
  return { bindings, unready }
}

export interface WebhookDrawerState {
  readonly open: boolean
  readonly tab: PatchbayWebhooksDrawerTab
  readonly choiceId: string | undefined
  readonly keeper: string | null
  /** The installation the drawer shows. */
  readonly target: string | null
  /** Grows with each request to open, so asking for the same tab twice is heard twice. */
  readonly requestSeq: number
}

export interface WebhookInventory {
  readonly inventory: WebhookInventoryPayload & WebhookInventoryRead
  /** Each declaration by the module address of its Add-on. */
  readonly byModule: ReadonlyMap<string, WebhookDeclarationInventory>
  readonly counts: WebhookCounts
  readonly loading: boolean
  readonly error: string | null
  /** Reads the declarations again. The answer is the number of the last read asked for. */
  readonly refresh: () => number
  readonly drawer: WebhookDrawerState
  readonly openDrawer: (installationId?: string, tab?: PatchbayWebhooksDrawerTab) => void
  readonly closeDrawer: () => void
  readonly selectInstallation: (installationId: string) => void
}

export interface WebhookInventoryInput {
  readonly isAdmin: boolean
  readonly practice: PatchbayPractice | null
  /** The reader may change webhooks on the rack as it stands. The drawer opens for no one else. */
  readonly canMutate: boolean
  readonly epoch: number
  /** Declarations given by the caller. The rack then reads none itself. */
  readonly initialDeclarations: readonly WebhookDeclarationInventory[] | undefined
  readonly transport: PatchbayTransport
  readonly refreshToken: number | undefined
  /** What the page address asks the drawer to open on. */
  readonly requested: PatchbayTriggersRequest | null | undefined
  readonly onConsumeRequested: (() => void) | undefined
  readonly mountedRef: RefObject<boolean>
}

const CLOSED_DRAWER: WebhookDrawerState = {
  open: false, tab: 'wizard', choiceId: undefined, keeper: null, target: null, requestSeq: 0,
}

export function useWebhookInventory(input: WebhookInventoryInput): WebhookInventory {
  const { isAdmin, practice, canMutate, epoch, initialDeclarations, transport, refreshToken, mountedRef } = input
  const readSeq = useRef(0)
  const [inventory, setInventory] = useState<WebhookInventoryPayload & WebhookInventoryRead>({
    declarations: initialDeclarations ?? [], complete: false, id: 0,
  })
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [drawer, setDrawer] = useState<WebhookDrawerState>(CLOSED_DRAWER)
  const abortRef = useRef<AbortController | null>(null)
  const inFlightRef = useRef(false)

  const read = useCallback(async () => {
    if (!isAdmin || practice !== null) return
    const id = ++readSeq.current
    abortRef.current?.abort()
    const ctrl = new AbortController()
    abortRef.current = ctrl
    inFlightRef.current = true
    const startEpoch = currentSessionEpoch()
    setLoading(true)
    try {
      const res = await fetchLaneAddonWebhooks(undefined, ctrl.signal)
      if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
      if (res.ok) {
        setInventory({ ...res.value, id })
        setError(null)
        return
      }
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
      if (res.error.status === 401 || res.error.status === 403 || res.error.status === 404) {
        setInventory({ declarations: [], complete: true, id })
        setError(null)
        return
      }
      setError(res.error.message)
    } finally {
      if (abortRef.current === ctrl) {
        inFlightRef.current = false
        if (mountedRef.current) setLoading(false)
      }
    }
  }, [isAdmin, practice, mountedRef])

  const closeDrawer = useCallback(() => setDrawer((shown) => (shown.open ? { ...shown, open: false } : shown)), [])
  const forgetInventory = () => {
    if (initialDeclarations === undefined) setInventory({ declarations: [], complete: false, id: 0 })
  }

  useEpochAdvance(epoch, () => {
    abortRef.current?.abort()
    closeDrawer()
    forgetInventory()
  })

  useEffect(() => {
    if (!canMutate) closeDrawer()
  }, [canMutate, closeDrawer])

  useEffect(() => {
    if (!isAdmin || practice !== null) {
      abortRef.current?.abort()
      inFlightRef.current = false
      closeDrawer()
      forgetInventory()
      return undefined
    }
    if (initialDeclarations === undefined && transport === defaultPatchbayTransport) void read()
    return () => {
      abortRef.current?.abort()
      inFlightRef.current = false
    }
  }, [isAdmin, practice, epoch, initialDeclarations, transport, refreshToken, read, closeDrawer])

  const showDrawer = useCallback((request: {
    readonly installationId?: string
    readonly tab?: PatchbayWebhooksDrawerTab
    readonly choiceId?: string
    readonly keeper?: string | null
    /** A read that runs now answers the request as well. */
    readonly skipIfInFlight?: boolean
  }) => {
    if (!canMutate) return
    setDrawer((shown) => ({
      open: true,
      tab: request.tab ?? (request.installationId !== undefined ? 'webhooks' : 'wizard'),
      choiceId: request.choiceId,
      keeper: request.keeper ?? null,
      target: request.installationId ?? null,
      requestSeq: shown.requestSeq + 1,
    }))
    if (initialDeclarations === undefined && !(request.skipIfInFlight && inFlightRef.current)) void read()
  }, [canMutate, initialDeclarations, read])

  const consumedKeyRef = useRef<string | null>(null)
  const onConsumeRef = useRef(input.onConsumeRequested)
  onConsumeRef.current = input.onConsumeRequested
  useEffect(() => {
    const req = input.requested
    if (req === null || req === undefined) {
      consumedKeyRef.current = null
      return
    }
    if (!canMutate) return
    const key = JSON.stringify([req.tab, req.installationId, req.choiceId, req.keeper])
    if (consumedKeyRef.current === key) return
    consumedKeyRef.current = key
    showDrawer({
      installationId: req.installationId ?? undefined,
      tab: req.tab,
      choiceId: req.choiceId,
      keeper: req.keeper ?? null,
      skipIfInFlight: true,
    })
    onConsumeRef.current?.()
  }, [input.requested, canMutate, showDrawer])

  const declarations = inventory.declarations
  const byModule = useMemo(() => new Map(declarations.map((decl) => [addonKey(decl), decl])), [declarations])
  const counts = useMemo(() => countWebhooks(declarations), [declarations])

  return {
    inventory,
    byModule,
    counts,
    loading,
    error,
    refresh: () => {
      void read()
      return readSeq.current
    },
    drawer,
    openDrawer: (installationId, tab) => showDrawer({ installationId, tab }),
    closeDrawer,
    selectInstallation: (installationId) => setDrawer((shown) => ({ ...shown, target: installationId })),
  }
}
