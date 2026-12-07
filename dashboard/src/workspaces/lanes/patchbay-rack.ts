/**
 * Interactive Eurorack Modular Patchbay Rack (`Lanes -> PATCHBAY`).
 *
 * 3-column anodized chassis connecting the 6-module universe:
 *   Col 1 (SOURCES):   Domain, Tools (`tool:<name>`), Lane Plugins (`addon:<run>/<inst>` out)
 *   Col 2 (UTILITIES): Join (`[k/n]` stepped LED), Gate (VCA lamp), Switch (branch router), Inserts
 *   Col 3 (VOICES):    Groups (4 polyphonic In jacks + Steal Q + feedback Out), Keepers, Plugin Actuators
 */

import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type PointerEvent as ReactPointerEvent,
  type SyntheticEvent,
} from 'react'
import { pushShellToast } from '../../shell/shell-state'
import type { GoalItem } from '../work/types'
import { PatchbayCablesSvg, type GhostWireState, type Point2D } from './patchbay-cables-svg'
import {
  canConnectJacks,
  createEmptyPatch,
  DOMAIN_SOURCES,
  evaluateGateState,
  extractJackModuleKey,
  FILTER_PRESETS,
  filterPatchByGoal,
  hasAddonActCable,
  isPatchOperatorProtected,
  nextUniqueSlug,
  parseInJack,
  parseOutJack,
  parseSwitchBranches,
  rejectReasonCode,
  renderPatchToml,
  shortJackLabel,
  shortPortLabel,
  validatePatchSlug,
  WAKE_OPTIONS,
  type GateEvalContext,
  type PatchbayAddonPort,
  type PatchbayCable,
  type PatchbayCategoryFilter,
  type PatchbayGroup,
  type PatchbayPatch,
  type PatchbaySnapshot,
  type PatchbayToolPort,
  type PatchbayUtility,
} from './patchbay-model'
import {
  defaultPatchbayTransport,
  normalizeOutPortSuffix,
  type PatchbayTransport,
} from './patchbay-relay'
import {
  traceCablePulse,
  traceSignalFlow,
  type SignalWave,
} from './patchbay-signal-flow'
import './patchbay.css'

const COLLAPSED_TOOLS_LIMIT = 4
const COLLAPSED_KEEPERS_LIMIT = 4

const CATEGORY_PILLS: readonly { readonly id: PatchbayCategoryFilter; readonly label: string }[] = [
  { id: 'all', label: 'ALL' },
  { id: 'goals', label: 'GOALS' },
  { id: 'tools', label: 'TOOLS' },
  { id: 'plugins', label: 'PLUGINS' },
  { id: 'groups', label: 'GROUPS' },
]

export interface PatchbayRackProps {
  readonly isAdmin: boolean
  readonly canWrite: boolean
  readonly goals?: readonly GoalItem[]
  readonly keeperNames?: readonly string[]
  readonly refreshToken?: number
  readonly transport?: PatchbayTransport
  readonly initialSnapshot?: PatchbaySnapshot
}

const GROUP_DEFAULT_OUT_PORTS: readonly string[] = [
  'task_submitted',
  'verdict_approved',
  'verdict_rejected',
  'all_idle',
  'stalled',
]

const KEEPER_DEFAULT_OUT_PORTS: readonly string[] = ['turn_closed']

function wiredOutPortsFor(moduleKey: string, cables: readonly PatchbayCable[]): readonly string[] {
  const prefix = `${moduleKey}.out.`
  const out: string[] = []
  for (const cable of cables) {
    if (cable.fromJack.startsWith(prefix)) {
      const port = cable.fromJack.slice(prefix.length)
      if (port.length > 0 && !out.includes(port)) out.push(port)
    }
  }
  return out
}

function mergeOutPorts(defaults: readonly string[], wired: readonly string[]): readonly string[] {
  if (wired.length === 0) return defaults
  const out = [...defaults]
  for (const port of wired) {
    if (!out.includes(port)) out.push(port)
  }
  return out
}

function PulseBoltIcon() {
  return html`
    <svg className="pb-bolt-icon" viewBox="0 0 12 12" width="10" height="10" aria-hidden="true">
      <path fill="currentColor" d="M7.2 0.8L2.2 6.8H5.6L4.8 11.2L9.8 5.2H6.4L7.2 0.8Z" />
    </svg>
  `
}

function defaultPortsForTool(tool: PatchbayToolPort): readonly string[] {
  const wanted = ['called', 'succeeded', 'failed']
  const available = tool.outPorts
    .map(normalizeOutPortSuffix)
    .filter((p) => p.length > 0 && p !== 'all')
  return available.length > 0 ? [...new Set(available)] : wanted
}

function mergeWiredTools(
  catalog: readonly PatchbayToolPort[],
  cables: readonly PatchbayCable[],
): readonly PatchbayToolPort[] {
  const byName = new Map(catalog.map((t) => [t.toolName, t]))
  for (const cable of cables) {
    const out = parseOutJack(cable.fromJack)
    if (out?.owner.kind !== 'tool') continue
    if (!byName.has(out.owner.name)) {
      byName.set(out.owner.name, {
        toolName: out.owner.name,
        category: 'wired',
        outPorts: ['called', 'succeeded', 'failed'],
      })
    }
  }
  return [...byName.values()]
}

function mergeWiredAddons(
  catalog: readonly PatchbayAddonPort[],
  cables: readonly PatchbayCable[],
): readonly PatchbayAddonPort[] {
  const byKey = new Map<string, {
    runId: string
    installationId: string
    outputs: Set<string>
    actions: Set<string>
    inPorts: Set<string>
    outPorts: Set<string>
  }>()
  const ensure = (runId: string, installationId: string) => {
    const key = `${runId}/${installationId}`
    let entry = byKey.get(key)
    if (!entry) {
      entry = {
        runId,
        installationId,
        outputs: new Set(),
        actions: new Set(),
        inPorts: new Set(['refresh']),
        outPorts: new Set(),
      }
      byKey.set(key, entry)
    }
    return entry
  }

  for (const a of catalog) {
    const entry = ensure(a.runId, a.installationId)
    for (const o of a.outputs) entry.outputs.add(o)
    for (const act of a.actions) entry.actions.add(act)
    for (const ip of a.inPorts) entry.inPorts.add(ip)
    for (const op of a.outPorts) entry.outPorts.add(op)
  }

  for (const cable of cables) {
    const out = parseOutJack(cable.fromJack)
    if (out?.owner.kind === 'addon') {
      const entry = ensure(out.owner.runId, out.owner.installationId)
      if (out.port.kind === 'addon_output') entry.outputs.add(out.port.outputId)
      else if (out.port.kind === 'addon_action_completed') entry.actions.add(out.port.actionId)
    }
    const inp = parseInJack(cable.toJack)
    if (inp?.target.kind === 'addon') {
      const entry = ensure(inp.target.runId, inp.target.installationId)
      if (inp.port.kind === 'addon_act') entry.actions.add(inp.port.actionId)
      else if (inp.port.kind === 'addon_refresh') entry.inPorts.add('refresh')
    }
  }

  return [...byKey.values()].map((e) => ({
    runId: e.runId,
    installationId: e.installationId,
    outputs: [...e.outputs],
    actions: [...e.actions],
    inPorts: [...e.inPorts],
    outPorts: [...e.outPorts],
  }))
}

function extractQuorumPorts(groupId: string, cables: readonly PatchbayCable[], preferredK: number): readonly number[] {
  const prefix = `group:${groupId}.in.quorum:`
  const ks = new Set<number>()
  for (const cable of cables) {
    if (cable.toJack.startsWith(prefix)) {
      const parsed = Number.parseInt(cable.toJack.slice(prefix.length), 10)
      if (Number.isSafeInteger(parsed) && parsed >= 1) ks.add(parsed)
    }
  }
  ks.add(Math.max(1, preferredK))
  return [...ks].sort((a, b) => a - b)
}

function clonePatch(patch: PatchbayPatch): PatchbayPatch {
  return {
    ...patch,
    utilities: patch.utilities.map((u) => ({
      ...u,
      slots: [...u.slots],
      branches: [...u.branches],
      joinProgress: u.joinProgress.map((jp) => ({
        ...jp,
        arrivedSlots: [...jp.arrivedSlots],
        requiredSlots: [...jp.requiredSlots],
      })),
    })),
    cables: patch.cables.map((c) => ({ ...c })),
    inserts: patch.inserts.map((ins) => ({ ...ins })),
  }
}

function emptyThroughput(): PatchbaySnapshot['goalThroughput'] {
  return {
    activeGoalCount: 0,
    patchedGroupCount: 0,
    idleVoiceCount: 0,
    busyVoiceCount: 0,
    queuedInboxCount: 0,
    stalledDigestCount: 0,
    activeCableCount: 0,
    linkedGoalIds: [],
  }
}

export function PatchbayRack(props: PatchbayRackProps) {
  const transport = props.transport ?? defaultPatchbayTransport
  const [chassisEl, setChassisEl] = useState<HTMLDivElement | null>(null)
  const mountedRef = useRef(true)
  const waveSeqRef = useRef(0)
  const waveTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  const [snapshot, setSnapshot] = useState<PatchbaySnapshot | null>(props.initialSnapshot ?? null)
  const [loading, setLoading] = useState(props.initialSnapshot === undefined)
  const [loadError, setLoadError] = useState<string | null>(null)

  const [selectedPatchId, setSelectedPatchId] = useState<string | null>(
    props.initialSnapshot?.patches[0]?.id ?? null,
  )
  const [draft, setDraft] = useState<PatchbayPatch | null>(
    props.initialSnapshot?.patches[0] ? clonePatch(props.initialSnapshot.patches[0]) : null,
  )
  const [isNewPatch, setIsNewPatch] = useState(false)
  const [dirty, setDirty] = useState(false)
  const [saving, setSaving] = useState(false)
  const [opError, setOpError] = useState<string | null>(null)

  const [creatingPatch, setCreatingPatch] = useState(false)
  const [newPatchSlug, setNewPatchSlug] = useState('')
  const [showToml, setShowToml] = useState(false)

  const [creatingGroup, setCreatingGroup] = useState(false)
  const [newGroupId, setNewGroupId] = useState('')
  const [newGroupName, setNewGroupName] = useState('')
  const [newGroupGoals, setNewGroupGoals] = useState('')

  const [focusedGoalId, setFocusedGoalId] = useState<string | null>(null)
  const [category, setCategory] = useState<PatchbayCategoryFilter>('all')
  const [toolFilter, setToolFilter] = useState('')
  const [showAllTools, setShowAllTools] = useState(false)
  const [showAllKeepers, setShowAllKeepers] = useState(false)
  const [quorumByGroup, setQuorumByGroup] = useState<Readonly<Record<string, number>>>({})

  const [armedOutJack, setArmedOutJack] = useState<string | null>(null)
  const [pointer, setPointer] = useState<Point2D | null>(null)
  const [hoveredInJack, setHoveredInJack] = useState<string | null>(null)
  const [selectedCableId, setSelectedCableId] = useState<string | null>(null)
  const [hoveredCableId, setHoveredCableId] = useState<string | null>(null)
  const [activeWave, setActiveWave] = useState<SignalWave | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      if (waveTimerRef.current !== null) clearTimeout(waveTimerRef.current)
    }
  }, [])

  const syncFromSnapshot = useCallback((next: PatchbaySnapshot, preferredPatchId?: string | null) => {
    setSnapshot(next)
    setLoadError(null)
    const targetId = preferredPatchId ?? selectedPatchId
    const matched = (targetId !== null ? next.patches.find((p) => p.id === targetId) : undefined)
      ?? next.patches[0]
      ?? null
    setSelectedPatchId(matched?.id ?? null)
    setDraft(matched ? clonePatch(matched) : null)
    setIsNewPatch(false)
    setDirty(false)
    setSelectedCableId(null)
    setArmedOutJack(null)
  }, [selectedPatchId])

  const loadSnapshot = useCallback(async (signal: AbortSignal, preferredPatchId?: string | null) => {
    setLoading(true)
    const res = await transport.loadSnapshot(signal)
    if (!mountedRef.current || signal.aborted) return
    setLoading(false)
    if (!res.ok) {
      setLoadError(res.error.message)
      return
    }
    syncFromSnapshot(res.value, preferredPatchId)
  }, [syncFromSnapshot, transport])

  const skipInitialFetchRef = useRef(props.initialSnapshot !== undefined)
  useEffect(() => {
    if (skipInitialFetchRef.current) {
      skipInitialFetchRef.current = false
      return undefined
    }
    const controller = new AbortController()
    void loadSnapshot(controller.signal)
    return () => controller.abort()
    // eslint-disable-next-line react-hooks/exhaustive-deps -- intentional refresh trigger on token/transport change
  }, [props.refreshToken, transport])

  // Escape disarms click-to-patch or closes cable strip.
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.key !== 'Escape') return
      if (armedOutJack !== null) {
        setArmedOutJack(null)
        setHoveredInJack(null)
        setPointer(null)
      } else if (selectedCableId !== null) {
        setSelectedCableId(null)
      } else if (creatingPatch) {
        setCreatingPatch(false)
      } else if (creatingGroup) {
        setCreatingGroup(false)
      }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [armedOutJack, selectedCableId, creatingPatch, creatingGroup])

  const groups = snapshot?.groups ?? []
  const patches = snapshot?.patches ?? []
  const throughput = snapshot?.goalThroughput ?? emptyThroughput()
  const utilities = draft?.utilities ?? []
  const cables = draft?.cables ?? []
  const inserts = draft?.inserts ?? []

  const isLocked = draft !== null && isPatchOperatorProtected(draft) && !props.isAdmin
  const isReadOnly = !props.canWrite || isLocked || draft === null
  const draftId = draft?.id ?? null
  const draftEnabled = draft?.enabled ?? false
  const peerEnabledPatches = useMemo(
    () => (draftId !== null && draftEnabled ? patches.filter((p) => p.enabled && p.id !== draftId) : []),
    [draftId, draftEnabled, patches],
  )

  const goalPhases = useMemo(() => {
    const map = new Map<string, string>()
    for (const g of props.goals ?? []) map.set(g.id, g.phase)
    return map
  }, [props.goals])

  const goalTitleById = useMemo(() => {
    const map = new Map<string, string>()
    for (const g of props.goals ?? []) map.set(g.id, g.title)
    return map
  }, [props.goals])

  const gateContext = useMemo<GateEvalContext>(
    () => ({ groups, goalPhases }),
    [groups, goalPhases],
  )

  const goalFilterIds = useMemo(() => {
    const set = new Set<string>(throughput.linkedGoalIds)
    for (const g of groups) {
      for (const gid of g.goals) set.add(gid)
    }
    for (const g of props.goals ?? []) {
      if (g.phase !== 'Completed' && g.phase !== 'Dropped') set.add(g.id)
    }
    return [...set]
  }, [throughput.linkedGoalIds, groups, props.goals])

  const goalScope = useMemo(
    () => filterPatchByGoal(draft, groups, focusedGoalId),
    [draft, groups, focusedGoalId],
  )

  const wiredJacks = useMemo(() => {
    const set = new Set<string>()
    for (const c of goalScope.visibleCables) {
      set.add(c.fromJack)
      set.add(c.toJack)
    }
    return set
  }, [goalScope.visibleCables])

  const wiredModuleKeys = useMemo(() => {
    const set = new Set<string>()
    for (const c of cables) {
      const s = extractJackModuleKey(c.fromJack)
      const t = extractJackModuleKey(c.toJack)
      if (s !== null) set.add(s)
      if (t !== null) set.add(t)
    }
    return set
  }, [cables])

  const allTools = useMemo(
    () => mergeWiredTools(snapshot?.availableTools ?? [], cables),
    [snapshot?.availableTools, cables],
  )

  const filteredTools = useMemo(() => {
    const q = toolFilter.trim().toLowerCase()
    const matched = q.length === 0
      ? allTools
      : allTools.filter(
          (t) => t.toolName.toLowerCase().includes(q) || t.category.toLowerCase().includes(q),
        )
    return [...matched].sort((a, b) => {
      const aw = wiredModuleKeys.has(`tool:${a.toolName}`) ? 0 : 1
      const bw = wiredModuleKeys.has(`tool:${b.toolName}`) ? 0 : 1
      if (aw !== bw) return aw - bw
      return a.toolName.localeCompare(b.toolName)
    })
  }, [allTools, toolFilter, wiredModuleKeys])

  const visibleTools = showAllTools || toolFilter.trim().length > 0
    ? filteredTools
    : filteredTools.slice(0, Math.max(COLLAPSED_TOOLS_LIMIT, filteredTools.filter((t) => wiredModuleKeys.has(`tool:${t.toolName}`)).length))

  const allAddons = useMemo(
    () => mergeWiredAddons(snapshot?.availableAddons ?? [], cables),
    [snapshot?.availableAddons, cables],
  )

  const directKeepers = useMemo(() => {
    const statusByName = new Map<string, 'IDLE' | 'BUSY'>()
    for (const g of groups) {
      for (const m of g.members) statusByName.set(m.name, m.status)
    }
    for (const name of props.keeperNames ?? []) {
      if (!statusByName.has(name)) statusByName.set(name, 'IDLE')
    }
    for (const c of cables) {
      const out = parseOutJack(c.fromJack)
      if (out?.owner.kind === 'keeper' && !statusByName.has(out.owner.name)) {
        statusByName.set(out.owner.name, 'IDLE')
      }
      const inp = parseInJack(c.toJack)
      if (inp?.target.kind === 'keeper' && !statusByName.has(inp.target.name)) {
        statusByName.set(inp.target.name, 'IDLE')
      }
    }
    return [...statusByName.entries()]
      .map(([name, status]) => ({ name, status, wired: wiredModuleKeys.has(`keeper:${name}`) }))
      .sort((a, b) => {
        if (a.wired !== b.wired) return a.wired ? -1 : 1
        return a.name.localeCompare(b.name)
      })
  }, [groups, props.keeperNames, cables, wiredModuleKeys])

  const visibleKeepers = showAllKeepers
    ? directKeepers
    : directKeepers.slice(0, Math.max(COLLAPSED_KEEPERS_LIMIT, directKeepers.filter((k) => k.wired).length))

  const reachedJacks = useMemo(
    () => new Set(activeWave?.reachedJacks ?? []),
    [activeWave],
  )
  const reachedModules = useMemo(
    () => new Set(activeWave?.reachedModules ?? []),
    [activeWave],
  )
  const blockedUtils = useMemo(
    () => new Set(activeWave?.blockedUtilities ?? []),
    [activeWave],
  )

  const triggerWave = useCallback((wave: SignalWave) => {
    if (waveTimerRef.current !== null) clearTimeout(waveTimerRef.current)
    setActiveWave(wave)
    waveTimerRef.current = setTimeout(() => {
      waveTimerRef.current = null
      if (mountedRef.current) setActiveWave(null)
    }, Math.max(700, wave.totalDurationMs))
  }, [])

  const handlePulseJack = useCallback((fromJack: string) => {
    waveSeqRef.current += 1
    const wave = traceSignalFlow(fromJack, goalScope.visibleCables, utilities, {
      waveId: waveSeqRef.current,
      gateContext,
    })
    triggerWave(wave)
  }, [goalScope.visibleCables, utilities, gateContext, triggerWave])

  const handlePulseCable = useCallback((cableId: string) => {
    waveSeqRef.current += 1
    const wave = traceCablePulse(cableId, goalScope.visibleCables, utilities, {
      waveId: waveSeqRef.current,
      gateContext,
    })
    triggerWave(wave)
  }, [goalScope.visibleCables, utilities, gateContext, triggerWave])

  const mutateDraft = useCallback((updater: (prev: PatchbayPatch) => PatchbayPatch) => {
    setDraft((prev) => {
      if (prev === null) return null
      const next = updater(prev)
      return { ...next, toml: renderPatchToml(next) }
    })
    setDirty(true)
    setOpError(null)
  }, [])

  const handleSelectPatch = (patchId: string) => {
    const found = patches.find((p) => p.id === patchId)
    if (!found) return
    setSelectedPatchId(found.id)
    setDraft(clonePatch(found))
    setIsNewPatch(false)
    setDirty(false)
    setSelectedCableId(null)
    setArmedOutJack(null)
    setOpError(null)
  }

  const handleCreatePatch = (event: SyntheticEvent) => {
    event.preventDefault()
    const slug = newPatchSlug.trim().toLowerCase()
    if (!validatePatchSlug(slug)) {
      setOpError('SLUG: [a-z0-9-]+')
      return
    }
    if (patches.some((p) => p.id === slug)) {
      setOpError(`EXISTS: ${slug}`)
      return
    }
    const created = createEmptyPatch(slug, slug)
    setSelectedPatchId(slug)
    setDraft(created)
    setIsNewPatch(true)
    setDirty(true)
    setCreatingPatch(false)
    setNewPatchSlug('')
    setSelectedCableId(null)
    setArmedOutJack(null)
    setOpError(null)
  }

  const handleSavePatch = async () => {
    if (draft === null || isReadOnly || saving) return
    setSaving(true)
    setOpError(null)
    const toml = renderPatchToml(draft)
    const res = await transport.savePatch(draft.id, toml)
    if (!mountedRef.current) return
    setSaving(false)
    if (!res.ok) {
      setOpError(res.error.message)
      pushShellToast(`SAVE ERR: ${res.error.message}`, 'error')
      return
    }
    switch (res.value.kind) {
      case 'saved': {
        const saved = res.value.patch
        setSnapshot((prev) => {
          if (prev === null) return prev
          const exists = prev.patches.some((p) => p.id === saved.id)
          const nextPatches = exists
            ? prev.patches.map((p) => (p.id === saved.id ? saved : p))
            : [...prev.patches, saved]
          const activeCableCount = nextPatches
            .filter((p) => p.enabled)
            .reduce((acc, p) => acc + p.cables.length, 0)
          return {
            ...prev,
            patches: nextPatches,
            goalThroughput: { ...prev.goalThroughput, activeCableCount },
          }
        })
        setDraft(clonePatch(saved))
        setSelectedPatchId(saved.id)
        setIsNewPatch(false)
        setDirty(false)
        pushShellToast(`SAVED ${saved.id}`, 'success')
        return
      }
      case 'validation_failure':
      case 'authority_denied':
        setOpError(res.value.reason)
        pushShellToast(res.value.reason, 'error')
        return
    }
  }

  const handleDeletePatch = async () => {
    if (draft === null || isReadOnly || saving) return
    if (isNewPatch) {
      const fallback = patches[0] ?? null
      setSelectedPatchId(fallback?.id ?? null)
      setDraft(fallback ? clonePatch(fallback) : null)
      setIsNewPatch(false)
      setDirty(false)
      return
    }
    setSaving(true)
    setOpError(null)
    const res = await transport.deletePatch(draft.id)
    if (!mountedRef.current) return
    setSaving(false)
    if (!res.ok) {
      setOpError(res.error.message)
      return
    }
    switch (res.value.kind) {
      case 'deleted': {
        const deletedId = res.value.id
        const remaining = patches.filter((p) => p.id !== deletedId)
        const activeCableCount = remaining
          .filter((p) => p.enabled)
          .reduce((acc, p) => acc + p.cables.length, 0)
        setSnapshot((prev) => (prev
          ? {
              ...prev,
              patches: remaining,
              goalThroughput: { ...prev.goalThroughput, activeCableCount },
            }
          : prev))
        const next = remaining[0] ?? null
        setSelectedPatchId(next?.id ?? null)
        setDraft(next ? clonePatch(next) : null)
        setDirty(false)
        setSelectedCableId(null)
        pushShellToast(`DEL ${deletedId}`, 'success')
        return
      }
      case 'not_found':
        setOpError(`NOT FOUND: ${res.value.id}`)
        return
      case 'authority_denied':
      case 'validation_failure':
        setOpError(res.value.reason)
        return
    }
  }

  const handleCreateGroup = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (!props.isAdmin || saving) return
    const gid = newGroupId.trim().toLowerCase()
    if (!validatePatchSlug(gid)) {
      setOpError('GROUP SLUG: [a-z0-9-]+')
      return
    }
    const goalsList = newGroupGoals
      .split(',')
      .map((s) => s.trim())
      .filter((s) => s.length > 0)
    setSaving(true)
    setOpError(null)
    const res = await transport.saveGroup({
      id: gid,
      name: newGroupName.trim() || gid,
      description: '',
      instructions: '',
      goals: goalsList,
    })
    if (!mountedRef.current) return
    setSaving(false)
    if (!res.ok) {
      setOpError(res.error.message)
      return
    }
    if (res.value.kind === 'saved') {
      const saved = res.value.group
      setSnapshot((prev) => {
        if (!prev) return prev
        const exists = prev.groups.some((g) => g.id === saved.id)
        return {
          ...prev,
          groups: exists
            ? prev.groups.map((g) => (g.id === saved.id ? saved : g))
            : [...prev.groups, saved],
        }
      })
      setCreatingGroup(false)
      setNewGroupId('')
      setNewGroupName('')
      setNewGroupGoals('')
      pushShellToast(`GROUP ${saved.id}`, 'success')
    } else {
      setOpError(res.value.reason)
    }
  }

  const handleDeleteGroup = async (groupId: string) => {
    if (!props.isAdmin || saving) return
    setSaving(true)
    setOpError(null)
    const res = await transport.deleteGroup(groupId)
    if (!mountedRef.current) return
    setSaving(false)
    if (!res.ok) {
      setOpError(res.error.message)
      return
    }
    switch (res.value.kind) {
      case 'deleted':
        setSnapshot((prev) => (prev ? { ...prev, groups: prev.groups.filter((g) => g.id !== groupId) } : prev))
        pushShellToast(`DEL GRP ${groupId}`, 'success')
        return
      case 'group_has_members':
        setOpError(`MEMBERS: ${res.value.members.join(', ')}`)
        return
      case 'not_found':
        setOpError(`NOT FOUND: ${res.value.id}`)
        return
      case 'validation_failure':
      case 'authority_denied':
        setOpError(res.value.reason)
        return
    }
  }

  const handleAddUtility = (kind: PatchbayUtility['kind']) => {
    if (isReadOnly || draft === null) return
    const prefix = kind === 'JOIN' ? 'join' : kind === 'GATE' ? 'gate' : 'switch'
    const id = nextUniqueSlug(prefix, draft.utilities.map((u) => u.id))
    const util: PatchbayUtility = kind === 'JOIN'
      ? { id, kind: 'JOIN', slots: ['a', 'b'], gate: null, branches: [], joinProgress: [] }
      : kind === 'GATE'
        ? { id, kind: 'GATE', slots: [], gate: 'approval_clear', branches: [], joinProgress: [] }
        : { id, kind: 'SWITCH', slots: [], gate: null, branches: ['ok=verdict:approved', 'fix=verdict:rejected'], joinProgress: [] }
    mutateDraft((prev) => ({ ...prev, utilities: [...prev.utilities, util] }))
  }

  const handleRemoveUtility = (utilityId: string) => {
    if (isReadOnly) return
    const prefix = `utility:${utilityId}.`
    mutateDraft((prev) => ({
      ...prev,
      utilities: prev.utilities.filter((u) => u.id !== utilityId),
      cables: prev.cables.filter((c) => !c.fromJack.startsWith(prefix) && !c.toJack.startsWith(prefix)),
    }))
    if (selectedCableId !== null) {
      const sel = cables.find((c) => c.id === selectedCableId)
      if (sel && (sel.fromJack.startsWith(prefix) || sel.toJack.startsWith(prefix))) {
        setSelectedCableId(null)
      }
    }
  }

  const handleUpdateUtilityGate = (utilityId: string, nextGate: string) => {
    if (isReadOnly) return
    mutateDraft((prev) => ({
      ...prev,
      utilities: prev.utilities.map((u) => (u.id === utilityId ? { ...u, gate: nextGate } : u)),
    }))
  }

  const handleAddJoinSlot = (utilityId: string) => {
    if (isReadOnly) return
    mutateDraft((prev) => ({
      ...prev,
      utilities: prev.utilities.map((u) => {
        if (u.id !== utilityId || u.kind !== 'JOIN') return u
        const nextSlot = nextUniqueSlug('s', u.slots)
        return { ...u, slots: [...u.slots, nextSlot] }
      }),
    }))
  }

  const handleClickOutJack = (jack: string) => {
    if (isReadOnly) return
    setSelectedCableId(null)
    setArmedOutJack((prev) => (prev === jack ? null : jack))
    setHoveredInJack(null)
  }

  const handleClickInJack = (toJack: string) => {
    if (isReadOnly || armedOutJack === null || draft === null) return
    const check = canConnectJacks(armedOutJack, toJack, utilities, cables, 'any', props.isAdmin, peerEnabledPatches)
    if (!check.ok) {
      setOpError(`${rejectReasonCode(check.reason)}: ${shortJackLabel(armedOutJack)} → ${shortJackLabel(toJack)}`)
      return
    }
    const id = nextUniqueSlug('cable', cables.map((c) => c.id))
    const newCable: PatchbayCable = {
      id,
      fromJack: armedOutJack,
      toJack,
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: toJack.includes('.in.dispatch_one') || toJack.includes('.in.route_owner'),
      gate: null,
      lastDigest: null,
    }
    const promotesAuthority = props.isAdmin && hasAddonActCable([newCable])
    const nextCables = [...cables, newCable]
    mutateDraft((prev) => ({
      ...prev,
      operatorAuthority: prev.operatorAuthority || promotesAuthority,
      cables: [...prev.cables, newCable],
    }))
    setArmedOutJack(null)
    setHoveredInJack(null)
    setPointer(null)
    setSelectedCableId(id)
    waveSeqRef.current += 1
    triggerWave(traceCablePulse(id, nextCables, utilities, { waveId: waveSeqRef.current, gateContext }))
  }

  const updateSelectedCable = (patchFields: Partial<PatchbayCable>) => {
    if (isReadOnly || selectedCableId === null) return
    mutateDraft((prev) => ({
      ...prev,
      cables: prev.cables.map((c) => (c.id === selectedCableId ? { ...c, ...patchFields } : c)),
    }))
  }

  const handleUnplugSelected = () => {
    if (isReadOnly || selectedCableId === null) return
    const target = selectedCableId
    mutateDraft((prev) => ({
      ...prev,
      cables: prev.cables.filter((c) => c.id !== target),
    }))
    setSelectedCableId(null)
  }

  const handleChassisPointerMove = (event: ReactPointerEvent<HTMLDivElement>) => {
    if (armedOutJack === null || chassisEl === null) return
    const rect = chassisEl.getBoundingClientRect()
    setPointer({ x: event.clientX - rect.left, y: event.clientY - rect.top })
  }

  const selectedCable = selectedCableId !== null
    ? cables.find((c) => c.id === selectedCableId) ?? null
    : null

  const ghostWire = useMemo<GhostWireState | null>(() => {
    if (armedOutJack === null) return null
    const compat = hoveredInJack !== null
      ? canConnectJacks(armedOutJack, hoveredInJack, utilities, cables, 'any', props.isAdmin, peerEnabledPatches).ok
      : true
    return {
      fromJack: armedOutJack,
      pointer,
      snappedInJack: hoveredInJack !== null && compat ? hoveredInJack : null,
      compatible: compat,
    }
  }, [armedOutJack, hoveredInJack, pointer, utilities, cables, props.isAdmin, peerEnabledPatches])

  const moduleDimmed = (moduleKey: string): boolean => {
    if (goalScope.activeModuleKeys !== null && !goalScope.activeModuleKeys.has(moduleKey)) {
      return true
    }
    return false
  }

  const showDomain = category === 'all' || category === 'goals'
  const showTools = category === 'all' || category === 'tools'
  const showPlugins = category === 'all' || category === 'plugins'
  const showGroups = category === 'all' || category === 'groups' || category === 'goals'
  const showKeepers = category === 'all' || category === 'groups'

  const renderOutJackRow = (
    jack: string,
    label: string,
    tone: 'trigger' | 'tool' | 'addon' | 'join' | 'gate' | 'stalled' = 'trigger',
    sub?: string,
  ) => {
    const isArmed = armedOutJack === jack
    const isWired = wiredJacks.has(jack)
    const isFlashing = reachedJacks.has(jack)
    return html`
      <div
        key=${jack}
        className="pb-jack-row pb-jack-row--out"
        data-tone=${tone}
        data-wired=${isWired ? 'true' : 'false'}
        data-armed=${isArmed ? 'true' : 'false'}
        data-flashing=${isFlashing ? 'true' : 'false'}
      >
        <button
          type="button"
          className="pb-pulse-btn"
          data-testid=${`pb-pulse-${jack}`}
          title=${`PULSE ${jack}`}
          aria-label=${`Pulse ${jack}`}
          onClick=${(e: SyntheticEvent) => {
            e.stopPropagation()
            handlePulseJack(jack)
          }}
        >
          <${PulseBoltIcon} />
        </button>
        <span className="pb-jack-label mono" title=${jack}>
          ${label}
          ${sub && html`<span className="pb-jack-sub">${sub}</span>`}
        </span>
        <button
          type="button"
          className="pb-jack pb-jack--out"
          data-pb-jack=${jack}
          data-pb-dir="out"
          data-testid=${`pb-jack-${jack}`}
          data-tone=${tone}
          data-wired=${isWired ? 'true' : 'false'}
          data-armed=${isArmed ? 'true' : 'false'}
          data-flashing=${isFlashing ? 'true' : 'false'}
          disabled=${isReadOnly}
          aria-pressed=${isArmed}
          aria-label=${`OUT ${jack}`}
          title=${isReadOnly ? `OUT ${jack} (LOCK)` : `OUT ${jack}`}
          onClick=${(e: SyntheticEvent) => {
            e.stopPropagation()
            handleClickOutJack(jack)
          }}
        >
          <span className="pb-jack-hole" aria-hidden="true"></span>
        </button>
      </div>
    `
  }

  const renderInJackRow = (
    jack: string,
    label: string,
    tone: 'trigger' | 'addon' | 'join' | 'gate' = 'trigger',
    trailing?: unknown,
  ) => {
    const isWired = wiredJacks.has(jack)
    const isFlashing = reachedJacks.has(jack)
    const compatResult = armedOutJack !== null
      ? canConnectJacks(armedOutJack, jack, utilities, cables, 'any', props.isAdmin, peerEnabledPatches)
      : null
    const compatAttr = compatResult === null ? 'idle' : compatResult.ok ? 'yes' : 'no'
    const reasonHint = compatResult !== null && !compatResult.ok
      ? ` [${rejectReasonCode(compatResult.reason)}]`
      : ''
    return html`
      <div
        key=${jack}
        className="pb-jack-row pb-jack-row--in"
        data-tone=${tone}
        data-wired=${isWired ? 'true' : 'false'}
        data-compat=${compatAttr}
        data-flashing=${isFlashing ? 'true' : 'false'}
      >
        <button
          type="button"
          className="pb-jack pb-jack--in"
          data-pb-jack=${jack}
          data-pb-dir="in"
          data-testid=${`pb-jack-${jack}`}
          data-tone=${tone}
          data-wired=${isWired ? 'true' : 'false'}
          data-compat=${compatAttr}
          data-flashing=${isFlashing ? 'true' : 'false'}
          disabled=${isReadOnly || armedOutJack === null}
          aria-label=${`IN ${jack}${reasonHint}`}
          title=${`IN ${jack}${reasonHint}`}
          onMouseEnter=${() => {
            if (armedOutJack !== null) setHoveredInJack(jack)
          }}
          onMouseLeave=${() => {
            if (hoveredInJack === jack) setHoveredInJack(null)
          }}
          onClick=${(e: SyntheticEvent) => {
            e.stopPropagation()
            handleClickInJack(jack)
          }}
        >
          <span className="pb-jack-hole" aria-hidden="true"></span>
        </button>
        <span className="pb-jack-label mono" title=${jack}>${label}</span>
        ${trailing}
      </div>
    `
  }

  const renderGroupModule = (group: PatchbayGroup) => {
    const moduleKey = `group:${group.id}`
    const preferredK = quorumByGroup[group.id] ?? 2
    const quorumKs = extractQuorumPorts(group.id, cables, preferredK)
    const idleCount = group.members.filter((m) => m.status === 'IDLE').length
    const busyCount = group.members.length - idleCount
    const hasStealQueue = group.inboxDepth > 0
    const inboxTooltip = hasStealQueue
      ? group.inboxItems.map((it) => `${it.subjectKey} (${it.cableId})`).join('\n')
      : 'STEAL Q: 0'

    return html`
      <article
        key=${group.id}
        className="pb-mod pb-mod--group"
        data-testid=${`pb-mod-group-${group.id}`}
        data-dimmed=${moduleDimmed(moduleKey) ? 'true' : 'false'}
        data-pulsed=${reachedModules.has(moduleKey) ? 'true' : 'false'}
      >
        <header className="pb-mod-head">
          <span className="pb-mod-tag">GRP</span>
          <span className="pb-mod-name mono" title=${group.description || group.id}>${group.name || group.id}</span>
          <span
            className="pb-steal-badge mono tnum"
            data-active=${hasStealQueue ? 'true' : 'false'}
            title=${inboxTooltip}
          >
            STEAL Q ${group.inboxDepth}
          </span>
          ${props.isAdmin && group.members.length === 0 && html`
            <button
              type="button"
              className="pb-icon-x"
              disabled=${saving}
              title=${`DEL ${group.id}`}
              aria-label=${`Delete group ${group.id}`}
              onClick=${() => void handleDeleteGroup(group.id)}
            >
              ×
            </button>
          `}
        </header>

        ${group.goals.length > 0 && html`
          <div className="pb-goal-tags">
            ${group.goals.map((gid) => html`
              <button
                key=${gid}
                type="button"
                className="pb-goal-tag mono"
                aria-pressed=${focusedGoalId === gid}
                title=${goalTitleById.get(gid) ?? gid}
                onClick=${() => setFocusedGoalId((prev) => (prev === gid ? null : gid))}
              >
                ${gid}
              </button>
            `)}
          </div>
        `}

        <div className="pb-voices" aria-label=${`${group.id} voices ${idleCount} idle ${busyCount} busy`}>
          ${group.members.length === 0
            ? html`<span className="pb-voice-empty mono">0 VOICES</span>`
            : group.members.map((member) => html`
                <span
                  key=${member.name}
                  className="pb-voice-chip mono"
                  data-status=${member.status.toLowerCase()}
                  title=${`${member.name}: ${member.status}`}
                >
                  <span className="pb-led pb-led--sm" data-state=${member.status === 'BUSY' ? 'busy' : 'idle'} aria-hidden="true"></span>
                  <span>${member.name}</span>
                </span>
              `)}
        </div>

        <div className="pb-mod-io pb-mod-io--split">
          <div className="pb-jack-col pb-jack-col--in">
            ${renderInJackRow(`group:${group.id}.in.dispatch_one`, 'DISP_1')}
            ${renderInJackRow(`group:${group.id}.in.route_owner`, 'OWNER')}
            ${renderInJackRow(`group:${group.id}.in.broadcast`, 'BCAST')}
            ${quorumKs.map((k) =>
              renderInJackRow(
                `group:${group.id}.in.quorum:${k}`,
                `Q:${k}`,
                'trigger',
                k === preferredK && !isReadOnly
                  ? html`
                      <span className="pb-q-step">
                        <button
                          type="button"
                          className="pb-step-btn"
                          aria-label=${`Decrease quorum for ${group.id}`}
                          disabled=${preferredK <= 1}
                          onClick=${() => setQuorumByGroup((p) => ({ ...p, [group.id]: Math.max(1, (p[group.id] ?? 2) - 1) }))}
                        >−</button>
                        <button
                          type="button"
                          className="pb-step-btn"
                          aria-label=${`Increase quorum for ${group.id}`}
                          onClick=${() => setQuorumByGroup((p) => ({ ...p, [group.id]: (p[group.id] ?? 2) + 1 }))}
                        >+</button>
                      </span>
                    `
                  : undefined,
              ),
            )}
          </div>
          <div className="pb-jack-col pb-jack-col--out">
            ${mergeOutPorts(GROUP_DEFAULT_OUT_PORTS, wiredOutPortsFor(moduleKey, cables)).map((port) =>
              renderOutJackRow(
                `group:${group.id}.out.${port}`,
                shortPortLabel(port),
                port === 'stalled' ? 'stalled' : 'trigger',
              ),
            )}
          </div>
        </div>
      </article>
    `
  }

  const renderUtilityModule = (util: PatchbayUtility) => {
    const moduleKey = `utility:${util.id}`
    const isBlocked = blockedUtils.has(util.id)
    const gateState = util.kind === 'GATE' ? evaluateGateState(util.gate, gateContext) : 'open'
    const branches = util.kind === 'SWITCH' ? parseSwitchBranches(util) : []
    const joinRows = util.kind === 'JOIN' && util.joinProgress.length > 0
      ? util.joinProgress
      : util.kind === 'JOIN'
        ? [{
            subjectKey: 'IDLE',
            arrivedSlots: [] as readonly string[],
            requiredSlots: util.slots,
            arrivedCount: 0,
            requiredCount: util.slots.length,
          }]
        : []

    return html`
      <article
        key=${util.id}
        className=${`pb-mod pb-mod--util pb-mod--${util.kind.toLowerCase()}`}
        data-testid=${`pb-mod-util-${util.id}`}
        data-dimmed=${moduleDimmed(moduleKey) ? 'true' : 'false'}
        data-pulsed=${reachedModules.has(moduleKey) ? 'true' : 'false'}
        data-blocked=${isBlocked ? 'true' : 'false'}
      >
        <header className="pb-mod-head">
          <span className="pb-mod-tag">${util.kind}</span>
          <span className="pb-mod-name mono">${util.id}</span>
          ${util.kind === 'GATE' && html`
            <span className="pb-gate-lamp mono" data-state=${gateState} title=${util.gate ?? 'true'}>
              <span className="pb-led pb-led--sm" data-state=${gateState === 'open' ? 'open' : gateState === 'closed' ? 'off' : 'warn'} aria-hidden="true"></span>
              ${gateState === 'open' ? 'OPEN' : gateState === 'closed' ? 'SHUT' : 'DYN'}
            </span>
          `}
          ${!isReadOnly && util.kind === 'JOIN' && html`
            <button
              type="button"
              className="pb-mini-btn mono"
              title="Add slot"
              aria-label=${`Add slot to ${util.id}`}
              onClick=${() => handleAddJoinSlot(util.id)}
            >+S</button>
          `}
          ${!isReadOnly && html`
            <button
              type="button"
              className="pb-icon-x"
              title=${`Remove ${util.id}`}
              aria-label=${`Remove utility ${util.id}`}
              onClick=${() => handleRemoveUtility(util.id)}
            >×</button>
          `}
        </header>

        ${util.kind === 'JOIN' && html`
          <div className="pb-join-meters" data-testid=${`pb-join-meter-${util.id}`}>
            ${joinRows.map((row) => {
              const arrivedSet = new Set(row.arrivedSlots)
              const slots = row.requiredSlots.length > 0 ? row.requiredSlots : util.slots
              return html`
                <div key=${row.subjectKey} className="pb-join-row mono" title=${`${row.subjectKey}: ${row.arrivedCount}/${row.requiredCount}`}>
                  <span className="pb-join-subj">${row.subjectKey}</span>
                  <span className="pb-led-bar" role="meter" aria-label=${`${util.id} ${row.subjectKey}`} aria-valuemin="0" aria-valuemax=${slots.length} aria-valuenow=${row.arrivedCount}>
                    ${slots.map((slot) => html`
                      <span
                        key=${slot}
                        className="pb-led-seg"
                        data-lit=${arrivedSet.has(slot) ? 'true' : 'false'}
                        title=${`${slot}: ${arrivedSet.has(slot) ? '1' : '0'}`}
                      ></span>
                    `)}
                  </span>
                  <span className="pb-join-ratio tnum">${row.arrivedCount}/${row.requiredCount}</span>
                </div>
              `
            })}
          </div>
          <div className="pb-mod-io pb-mod-io--split">
            <div className="pb-jack-col pb-jack-col--in">
              ${util.slots.map((slot) => renderInJackRow(`utility:${util.id}.in.slot:${slot}`, slot.toUpperCase(), 'join'))}
            </div>
            <div className="pb-jack-col pb-jack-col--out">
              ${renderOutJackRow(`utility:${util.id}.out.fire`, 'FIRE', 'join')}
            </div>
          </div>
        `}

        ${util.kind === 'GATE' && html`
          <div className="pb-gate-expr">
            ${isReadOnly
              ? html`<span className="pb-token mono">${util.gate ?? 'true'}</span>`
              : html`
                  <input
                    type="text"
                    className="pb-inline-input mono"
                    aria-label=${`Gate condition for ${util.id}`}
                    value=${util.gate ?? ''}
                    placeholder="approval_clear"
                    onInput=${(e: SyntheticEvent<HTMLInputElement>) =>
                      handleUpdateUtilityGate(util.id, e.currentTarget.value)}
                  />
                `}
          </div>
          <div className="pb-mod-io pb-mod-io--split">
            <div className="pb-jack-col pb-jack-col--in">
              ${renderInJackRow(`utility:${util.id}.in.trigger`, 'TRIG', 'gate')}
            </div>
            <div className="pb-jack-col pb-jack-col--out">
              ${renderOutJackRow(`utility:${util.id}.out.fire`, 'FIRE', 'gate')}
            </div>
          </div>
        `}

        ${util.kind === 'SWITCH' && html`
          <div className="pb-mod-io pb-mod-io--split">
            <div className="pb-jack-col pb-jack-col--in">
              ${renderInJackRow(`utility:${util.id}.in.trigger`, 'TRIG')}
            </div>
            <div className="pb-jack-col pb-jack-col--out">
              ${branches.map((br) =>
                renderOutJackRow(`utility:${util.id}.out.branch:${br.name}`, br.name.toUpperCase(), 'trigger', br.filter === 'any' ? undefined : br.filter.replace(/^verdict:/, '')),
              )}
            </div>
          </div>
        `}
      </article>
    `
  }

  const faultsCount =
    (snapshot?.stateError ? 1 : 0)
    + (snapshot?.refusedGroups.length ?? 0)
    + (snapshot?.refusedPatches.length ?? 0)
    + (snapshot?.unresolvedKeepers.length ?? 0)

  const layoutSignature = [
    draft?.id ?? '',
    category,
    focusedGoalId ?? 'all',
    showAllTools ? '1' : '0',
    toolFilter,
    showAllKeepers ? '1' : '0',
    utilities.map((u) => `${u.id}:${u.slots.length}:${u.branches.length}:${u.joinProgress.length}`).join(','),
    groups.map((g) => `${g.id}:${g.members.length}:${quorumByGroup[g.id] ?? 2}`).join(','),
    allAddons.map((a) => `${a.runId}/${a.installationId}:${a.outputs.length}:${a.actions.length}`).join(','),
    inserts.length,
    selectedCableId ?? '',
  ].join('|')

  const displayedActiveCables = draft ? goalScope.visibleCables.length : throughput.activeCableCount
  const idleVoices = snapshot ? throughput.idleVoiceCount : 0
  const busyVoices = snapshot ? throughput.busyVoiceCount : 0

  return html`
    <section className="pb-root" data-testid="patchbay-rack-root" aria-label="Eurorack Patchbay">
      <div className="pb-strip" data-testid="patchbay-efficiency-strip">
        <div className="pb-strip-controls">
          <div className="pb-patch-select-wrap">
            <span
              className="pb-led"
              data-state=${draft?.enabled ? 'open' : 'off'}
              title=${draft?.enabled ? 'ENABLED' : 'BYPASS'}
              aria-hidden="true"
            ></span>
            <select
              className="pb-select mono"
              data-testid="patchbay-patch-select"
              aria-label="Patch"
              value=${selectedPatchId ?? ''}
              disabled=${patches.length === 0 && !isNewPatch}
              onChange=${(e: SyntheticEvent<HTMLSelectElement>) => handleSelectPatch(e.currentTarget.value)}
            >
              ${isNewPatch && draft !== null && html`
                <option value=${draft.id}>${draft.id} *</option>
              `}
              ${patches.length === 0 && !isNewPatch && html`
                <option value="">NO PATCH</option>
              `}
              ${patches.map((p) => html`
                <option key=${p.id} value=${p.id}>
                  ${p.id}${isPatchOperatorProtected(p) ? ' [OP]' : ''}
                </option>
              `)}
            </select>
          </div>

          ${draft !== null && html`
            <button
              type="button"
              className="pb-btn mono"
              data-testid="patchbay-toggle-enabled"
              data-active=${draft.enabled ? 'true' : 'false'}
              disabled=${isReadOnly || saving}
              aria-pressed=${draft.enabled}
              title="Toggle patch enabled"
              onClick=${() => mutateDraft((p) => ({ ...p, enabled: !p.enabled }))}
            >
              ${draft.enabled ? 'ON' : 'OFF'}
            </button>
          `}

          ${props.canWrite && !creatingPatch && html`
            <button
              type="button"
              className="pb-btn mono"
              data-testid="patchbay-new-patch-btn"
              onClick=${() => {
                setCreatingPatch(true)
                setNewPatchSlug(nextUniqueSlug('patch', patches.map((p) => p.id)))
              }}
            >
              + PATCH
            </button>
          `}

          ${creatingPatch && html`
            <form className="pb-inline-form" onSubmit=${handleCreatePatch}>
              <input
                type="text"
                className="pb-inline-input mono"
                data-testid="patchbay-new-patch-input"
                aria-label="Patch slug"
                value=${newPatchSlug}
                placeholder="build-loop"
                onInput=${(e: SyntheticEvent<HTMLInputElement>) => setNewPatchSlug(e.currentTarget.value)}
              />
              <button type="submit" className="pb-btn pb-btn--accent mono">OK</button>
              <button type="button" className="pb-btn mono" onClick=${() => setCreatingPatch(false)}>×</button>
            </form>
          `}

          ${draft !== null && html`
            <button
              type="button"
              className=${`pb-btn mono ${dirty ? 'pb-btn--accent' : ''}`}
              data-testid="patchbay-save-btn"
              disabled=${isReadOnly || saving || (!dirty && !isNewPatch)}
              onClick=${() => void handleSavePatch()}
            >
              ${saving ? '…' : dirty ? 'SAVE *' : 'SAVE'}
            </button>
            <button
              type="button"
              className="pb-btn mono"
              data-testid="patchbay-toml-btn"
              aria-pressed=${showToml}
              onClick=${() => setShowToml((v) => !v)}
            >
              TOML
            </button>
            ${!isReadOnly && html`
              <button
                type="button"
                className="pb-btn pb-btn--danger mono"
                data-testid="patchbay-delete-btn"
                disabled=${saving}
                title=${`Delete ${draft.id}`}
                onClick=${() => void handleDeletePatch()}
              >
                DEL
              </button>
            `}
          `}

          ${isLocked && html`
            <span
              className="pb-lock-badge mono"
              data-testid="patchbay-lock-badge"
              title="Operator-protected patch: operator_authority, inserts, or in.act cables (Admin only)"
            >
              LOCK
            </span>
          `}
        </div>

        <dl className="pb-meters" aria-label="Goal efficiency">
          <div className="pb-meter" title="Active Goals">
            <dt>GOALS</dt>
            <dd className="mono tnum">${throughput.activeGoalCount}</dd>
          </div>
          <div className="pb-meter" data-testid="pb-meter-groups" title="Patched / Total Groups">
            <dt>GROUPS</dt>
            <dd className="mono tnum">${throughput.patchedGroupCount}/${groups.length}</dd>
          </div>
          <div className="pb-meter" data-tone="info" title="Active Cables">
            <dt>CABLES</dt>
            <dd className="mono tnum">${displayedActiveCables}</dd>
          </div>
          <div className="pb-meter" data-tone="ok" title="Idle / Busy Keeper Voices">
            <dt>IDLE/BUSY</dt>
            <dd className="mono tnum">${idleVoices}/${busyVoices}</dd>
          </div>
          <div className="pb-meter" data-tone=${throughput.queuedInboxCount > 0 ? 'warn' : undefined} title="Group Work-Stealing Queue Depth">
            <dt>STEAL Q</dt>
            <dd className="mono tnum">${throughput.queuedInboxCount}</dd>
          </div>
          <div className="pb-meter" data-tone=${throughput.stalledDigestCount > 0 ? 'err' : undefined} title="Sample & Hold Stalled Digests">
            <dt>STALLED</dt>
            <dd className="mono tnum">${throughput.stalledDigestCount}</dd>
          </div>
        </dl>
      </div>

      <div className="pb-toolbar">
        <div className="pb-pill-group" role="group" aria-label="Module category">
          ${CATEGORY_PILLS.map((pill) => html`
            <button
              key=${pill.id}
              type="button"
              className="pb-cat-btn mono"
              data-testid=${`pb-cat-${pill.id}`}
              aria-pressed=${category === pill.id}
              onClick=${() => setCategory(pill.id)}
            >
              ${pill.label}
            </button>
          `)}
        </div>

        ${goalFilterIds.length > 0 && html`
          <div className="pb-goal-chips" role="group" aria-label="Goal filter">
            <button
              type="button"
              className="pb-goal-chip mono"
              aria-pressed=${focusedGoalId === null}
              onClick=${() => setFocusedGoalId(null)}
            >
              ALL GOALS
            </button>
            ${goalFilterIds.map((gid) => html`
              <button
                key=${gid}
                type="button"
                className="pb-goal-chip mono"
                data-testid=${`pb-goal-chip-${gid}`}
                aria-pressed=${focusedGoalId === gid}
                title=${goalTitleById.get(gid) ?? gid}
                onClick=${() => setFocusedGoalId((prev) => (prev === gid ? null : gid))}
              >
                ${gid}
              </button>
            `)}
          </div>
        `}

        <div className="pb-util-actions">
          ${!isReadOnly && html`
            <button type="button" className="pb-btn pb-btn--join mono" data-testid="pb-add-join" onClick=${() => handleAddUtility('JOIN')}>+ JOIN</button>
            <button type="button" className="pb-btn pb-btn--gate mono" data-testid="pb-add-gate" onClick=${() => handleAddUtility('GATE')}>+ GATE</button>
            <button type="button" className="pb-btn mono" data-testid="pb-add-switch" onClick=${() => handleAddUtility('SWITCH')}>+ SWITCH</button>
          `}
          ${props.isAdmin && !creatingGroup && html`
            <button type="button" className="pb-btn mono" data-testid="pb-add-group" onClick=${() => setCreatingGroup(true)}>+ GRP</button>
          `}
        </div>
      </div>

      ${creatingGroup && props.isAdmin && html`
        <form className="pb-subbar pb-inline-form" data-testid="pb-group-form" onSubmit=${(e: SyntheticEvent) => void handleCreateGroup(e)}>
          <span className="pb-mod-tag">GRP</span>
          <input
            type="text"
            className="pb-inline-input mono"
            aria-label="Group id"
            placeholder="reviewers"
            value=${newGroupId}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => setNewGroupId(e.currentTarget.value)}
          />
          <input
            type="text"
            className="pb-inline-input"
            aria-label="Group name"
            placeholder="Name"
            value=${newGroupName}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => setNewGroupName(e.currentTarget.value)}
          />
          <input
            type="text"
            className="pb-inline-input mono"
            aria-label="Goal IDs"
            placeholder="g-1,g-2"
            value=${newGroupGoals}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => setNewGroupGoals(e.currentTarget.value)}
          />
          <button type="submit" className="pb-btn pb-btn--accent mono" disabled=${saving}>SAVE GRP</button>
          <button type="button" className="pb-btn mono" onClick=${() => setCreatingGroup(false)}>×</button>
        </form>
      `}

      ${armedOutJack !== null && html`
        <div className="pb-subbar pb-subbar--armed mono" data-testid="patchbay-armed-strip">
          <span className="pb-led pb-led--sm" data-state="warn" aria-hidden="true"></span>
          <span>PATCH</span>
          <span className="pb-token">${shortJackLabel(armedOutJack)}</span>
          <span aria-hidden="true">→</span>
          <span>${hoveredInJack !== null ? shortJackLabel(hoveredInJack) : 'IN'}</span>
          <button
            type="button"
            className="pb-btn mono"
            onClick=${() => {
              setArmedOutJack(null)
              setHoveredInJack(null)
              setPointer(null)
            }}
          >
            ESC
          </button>
        </div>
      `}

      ${selectedCable !== null && html`
        <div className="pb-subbar pb-subbar--cable mono" data-testid="patchbay-cable-strip" role="region" aria-label="Cable config">
          <span className="pb-cable-route" title=${`${selectedCable.fromJack} → ${selectedCable.toJack}`}>
            ${shortJackLabel(selectedCable.fromJack)} <span aria-hidden="true">──▶</span> ${shortJackLabel(selectedCable.toJack)}
          </span>
          <div className="pb-seg" role="group" aria-label="Wake mode">
            ${WAKE_OPTIONS.map((opt) => html`
              <button
                key=${opt.mode}
                type="button"
                className="pb-seg-btn mono"
                data-testid=${`pb-wake-${opt.mode}`}
                disabled=${isReadOnly}
                aria-pressed=${selectedCable.wake === opt.mode}
                onClick=${() => updateSelectedCable({ wake: opt.mode })}
              >
                ${opt.label}
              </button>
            `)}
          </div>
          <label className="pb-strip-field">
            <span>WHEN</span>
            <input
              type="text"
              list="pb-filter-presets"
              className="pb-inline-input mono"
              data-testid="pb-cable-when"
              disabled=${isReadOnly}
              value=${selectedCable.whenFilter}
              onInput=${(e: SyntheticEvent<HTMLInputElement>) =>
                updateSelectedCable({ whenFilter: e.currentTarget.value })}
            />
            <datalist id="pb-filter-presets">
              ${FILTER_PRESETS.map((f) => html`<option key=${f} value=${f}></option>`)}
            </datalist>
          </label>
          <label className="pb-strip-field">
            <span>GATE</span>
            <input
              type="text"
              className="pb-inline-input mono"
              data-testid="pb-cable-gate"
              disabled=${isReadOnly}
              placeholder="—"
              value=${selectedCable.gate ?? ''}
              onInput=${(e: SyntheticEvent<HTMLInputElement>) =>
                updateSelectedCable({ gate: e.currentTarget.value.trim() === '' ? null : e.currentTarget.value })}
            />
          </label>
          <button
            type="button"
            className="pb-btn mono"
            data-testid="pb-cable-excl"
            disabled=${isReadOnly}
            aria-pressed=${selectedCable.excludeActor}
            title="exclude_actor"
            onClick=${() => updateSelectedCable({ excludeActor: !selectedCable.excludeActor })}
          >
            EXCL SELF
          </button>
          <button
            type="button"
            className="pb-btn pb-btn--pulse mono"
            data-testid="pb-cable-pulse"
            onClick=${() => handlePulseCable(selectedCable.id)}
          >
            <${PulseBoltIcon} />
            PULSE
          </button>
          ${!isReadOnly && html`
            <button
              type="button"
              className="pb-btn pb-btn--danger mono"
              data-testid="pb-cable-unplug"
              onClick=${handleUnplugSelected}
            >
              UNPLUG
            </button>
          `}
          <button
            type="button"
            className="pb-icon-x"
            aria-label="Close cable bar"
            onClick=${() => setSelectedCableId(null)}
          >×</button>
        </div>
      `}

      ${(loadError !== null || opError !== null) && html`
        <div className="pb-alert mono" role="alert" data-testid="patchbay-error">
          <span>ERR</span>
          <span>${opError ?? loadError}</span>
          ${opError !== null && html`
            <button type="button" className="pb-icon-x" aria-label="Dismiss" onClick=${() => setOpError(null)}>×</button>
          `}
        </div>
      `}

      ${showToml && draft !== null && html`
        <pre className="pb-toml-drawer mono" data-testid="patchbay-toml-preview">${renderPatchToml(draft)}</pre>
      `}

      <div
        className="pb-chassis"
        data-testid="patchbay-chassis"
        data-loading=${loading ? 'true' : 'false'}
        data-patching=${armedOutJack !== null ? 'true' : 'false'}
        ref=${setChassisEl}
        onPointerMove=${handleChassisPointerMove}
        onClick=${() => {
          if (armedOutJack !== null) {
            setArmedOutJack(null)
            setHoveredInJack(null)
            setPointer(null)
          } else if (selectedCableId !== null) {
            setSelectedCableId(null)
          }
        }}
      >
        <div className="pb-rail pb-rail--top" aria-hidden="true">
          <span className="pb-screw"></span>
          <span className="pb-rail-label mono">SOURCES · TAP OUT</span>
          <span className="pb-screw"></span>
          <span className="pb-rail-label mono">UTILITIES · CONDITION</span>
          <span className="pb-screw"></span>
          <span className="pb-rail-label mono">VOICES · ACTUATORS</span>
          <span className="pb-screw"></span>
        </div>

        <${PatchbayCablesSvg}
          chassisEl=${chassisEl}
          cables=${goalScope.visibleCables}
          utilities=${utilities}
          gateContext=${gateContext}
          selectedCableId=${selectedCableId}
          hoveredCableId=${hoveredCableId}
          ghostWire=${ghostWire}
          activeWave=${activeWave}
          layoutSignature=${layoutSignature}
          onSelectCable=${(id: string) => {
            setArmedOutJack(null)
            setSelectedCableId((prev) => (prev === id ? null : id))
          }}
          onHoverCable=${setHoveredCableId}
        />

        <div className="pb-grid">
          <div className="pb-col pb-col--sources" aria-label="Sources">
            ${showDomain && html`
              <article className="pb-mod pb-mod--domain" data-testid="pb-mod-domain">
                <header className="pb-mod-head">
                  <span className="pb-mod-tag">DOM</span>
                  <span className="pb-mod-name mono">DOMAIN</span>
                  <span className="pb-mod-dir mono">TAP</span>
                </header>
                <div className="pb-domain-list">
                  ${DOMAIN_SOURCES.map((dom) => {
                    const key = `domain:${dom.source}`
                    return html`
                      <div key=${dom.source} className="pb-submod" data-dimmed=${moduleDimmed(key) ? 'true' : 'false'}>
                        <span className="pb-submod-name mono">${dom.label}</span>
                        <div className="pb-jack-col pb-jack-col--out">
                          ${mergeOutPorts(dom.ports, wiredOutPortsFor(key, cables)).map((port) =>
                            renderOutJackRow(`domain:${dom.source}.out.${port}`, shortPortLabel(port), 'trigger'),
                          )}
                        </div>
                      </div>
                    `
                  })}
                </div>
              </article>
            `}

            ${showPlugins && allAddons.map((addon) => {
              const key = `addon:${addon.runId}/${addon.installationId}`
              const baseOutPorts = [
                ...addon.outputs,
                ...addon.actions.map((act) => `action_completed:${act}`),
              ]
              const mergedOutPorts = mergeOutPorts(
                baseOutPorts.length > 0 ? baseOutPorts : ['all'],
                wiredOutPortsFor(key, cables),
              )
              return html`
                <article
                  key=${`src-${key}`}
                  className="pb-mod pb-mod--addon"
                  data-testid=${`pb-mod-addon-out-${addon.runId}-${addon.installationId}`}
                  data-dimmed=${moduleDimmed(key) ? 'true' : 'false'}
                >
                  <header className="pb-mod-head">
                    <span className="pb-mod-tag">PLG</span>
                    <span className="pb-mod-name mono" title=${key}>${addon.installationId}</span>
                    <span className="pb-mod-dir mono">${addon.runId}</span>
                  </header>
                  <div className="pb-jack-col pb-jack-col--out">
                    ${mergedOutPorts.map((port) =>
                      renderOutJackRow(`${key}.out.${port}`, shortPortLabel(port), 'addon'),
                    )}
                  </div>
                </article>
              `
            })}

            ${showTools && html`
              <article className="pb-mod pb-mod--tools" data-testid="pb-mod-tools">
                <header className="pb-mod-head">
                  <span className="pb-mod-tag">TOOL</span>
                  <span className="pb-mod-name mono">TOOLS</span>
                  <span className="pb-mod-count mono tnum">${filteredTools.length}</span>
                </header>
                <input
                  type="search"
                  className="pb-inline-input pb-tool-filter mono"
                  data-testid="pb-tool-filter"
                  aria-label="Filter tools"
                  placeholder="FILTER…"
                  value=${toolFilter}
                  onInput=${(e: SyntheticEvent<HTMLInputElement>) => setToolFilter(e.currentTarget.value)}
                />
                <div className="pb-tool-list">
                  ${visibleTools.length === 0
                    ? html`<span className="pb-voice-empty mono">0 TOOLS</span>`
                    : visibleTools.map((tool) => {
                        const key = `tool:${tool.toolName}`
                        const ports = mergeOutPorts(defaultPortsForTool(tool), wiredOutPortsFor(key, cables))
                        return html`
                          <div key=${tool.toolName} className="pb-tool-row" data-dimmed=${moduleDimmed(key) ? 'true' : 'false'}>
                            <span className="pb-tool-name mono" title=${`tool:${tool.toolName} (${tool.category})`}>
                              ${tool.toolName}
                            </span>
                            <div className="pb-tool-jacks">
                              ${ports.map((port) =>
                                renderOutJackRow(`tool:${tool.toolName}.out.${port}`, shortPortLabel(port), 'tool'),
                              )}
                            </div>
                          </div>
                        `
                      })}
                </div>
                ${toolFilter.trim().length === 0 && filteredTools.length > visibleTools.length && html`
                  <button
                    type="button"
                    className="pb-mini-btn pb-expand-btn mono"
                    onClick=${() => setShowAllTools(true)}
                  >
                    +${filteredTools.length - visibleTools.length}
                  </button>
                `}
                ${showAllTools && filteredTools.length > COLLAPSED_TOOLS_LIMIT && html`
                  <button
                    type="button"
                    className="pb-mini-btn pb-expand-btn mono"
                    onClick=${() => setShowAllTools(false)}
                  >
                    −
                  </button>
                `}
              </article>
            `}
          </div>

          <div className="pb-col pb-col--utils" aria-label="Utilities">
            ${utilities.length === 0
              ? html`
                  <div className="pb-blank-hp" data-testid="pb-util-blank">
                    <span className="pb-blank-screw"></span>
                    <span className="mono">4HP · UTIL</span>
                    <span className="pb-blank-screw"></span>
                  </div>
                `
              : utilities.map(renderUtilityModule)}

            ${inserts.length > 0 && html`
              <article className="pb-mod pb-mod--inserts" data-testid="pb-mod-inserts">
                <header className="pb-mod-head">
                  <span className="pb-mod-tag">INS</span>
                  <span className="pb-mod-name mono">SEND/RET</span>
                  <span className="pb-lock-badge mono">OP</span>
                </header>
                <div className="pb-insert-list">
                  ${inserts.map((ins) => html`
                    <div key=${ins.id} className="pb-insert-row mono" title=${`${ins.id}: ${ins.scope} @ ${ins.point}`}>
                      <span className="pb-insert-pt">${ins.point}</span>
                      <span className="pb-insert-scope">${ins.scope}</span>
                      ${ins.gate && html`<span className="pb-token">${ins.gate}</span>`}
                      ${ins.addon && html`<span className="pb-token">${ins.addon}</span>`}
                    </div>
                  `)}
                </div>
              </article>
            `}

            ${faultsCount > 0 && html`
              <article className="pb-mod pb-mod--fault" data-testid="pb-mod-faults">
                <header className="pb-mod-head">
                  <span className="pb-mod-tag">ERR</span>
                  <span className="pb-mod-name mono">FAULTS</span>
                  <span className="pb-mod-count mono tnum">${faultsCount}</span>
                </header>
                <div className="pb-fault-list mono">
                  ${snapshot?.stateError && html`
                    <div className="pb-fault-row" title=${snapshot.stateError}>STATE · ${snapshot.stateError}</div>
                  `}
                  ${snapshot?.refusedPatches.map((f) => html`
                    <div key=${`rp-${f.idOrFile}`} className="pb-fault-row" title=${f.detail ?? f.reason}>
                      ${f.idOrFile} · ${f.reason}
                    </div>
                  `)}
                  ${snapshot?.refusedGroups.map((f) => html`
                    <div key=${`rg-${f.idOrFile}`} className="pb-fault-row" title=${f.detail ?? f.reason}>
                      ${f.idOrFile} · ${f.reason}
                    </div>
                  `)}
                  ${snapshot?.unresolvedKeepers.map((u) => html`
                    <div key=${`uk-${u.keeperName}`} className="pb-fault-row" title=${u.detail ?? u.groupRef}>
                      ${u.keeperName} · ${u.status}
                    </div>
                  `)}
                </div>
              </article>
            `}
          </div>

          <div className="pb-col pb-col--voices" aria-label="Voices and Actuators">
            ${showGroups && groups.map(renderGroupModule)}

            ${showKeepers && directKeepers.length > 0 && html`
              <article className="pb-mod pb-mod--keepers" data-testid="pb-mod-keepers">
                <header className="pb-mod-head">
                  <span className="pb-mod-tag">KPR</span>
                  <span className="pb-mod-name mono">KEEPERS</span>
                  <span className="pb-mod-count mono tnum">${directKeepers.length}</span>
                </header>
                <div className="pb-keeper-list">
                  ${visibleKeepers.map((k) => {
                    const key = `keeper:${k.name}`
                    return html`
                      <div
                        key=${k.name}
                        className="pb-keeper-row"
                        data-dimmed=${moduleDimmed(key) ? 'true' : 'false'}
                        data-pulsed=${reachedModules.has(key) ? 'true' : 'false'}
                      >
                        ${renderInJackRow(
                          `keeper:${k.name}.in.inbox`,
                          k.name,
                          'trigger',
                          html`<span className="pb-led pb-led--sm" data-state=${k.status === 'BUSY' ? 'busy' : 'idle'} aria-hidden="true"></span>`,
                        )}
                        <div className="pb-jack-col pb-jack-col--out">
                          ${mergeOutPorts(KEEPER_DEFAULT_OUT_PORTS, wiredOutPortsFor(key, cables)).map((port) =>
                            renderOutJackRow(
                              `keeper:${k.name}.out.${port}`,
                              shortPortLabel(port),
                              port === 'stalled' ? 'stalled' : 'trigger',
                            ),
                          )}
                        </div>
                      </div>
                    `
                  })}
                </div>
                ${directKeepers.length > visibleKeepers.length && html`
                  <button
                    type="button"
                    className="pb-mini-btn pb-expand-btn mono"
                    onClick=${() => setShowAllKeepers(true)}
                  >
                    +${directKeepers.length - visibleKeepers.length}
                  </button>
                `}
                ${showAllKeepers && directKeepers.length > COLLAPSED_KEEPERS_LIMIT && html`
                  <button
                    type="button"
                    className="pb-mini-btn pb-expand-btn mono"
                    onClick=${() => setShowAllKeepers(false)}
                  >
                    −
                  </button>
                `}
              </article>
            `}

            ${showPlugins && allAddons.map((addon) => {
              const key = `addon:${addon.runId}/${addon.installationId}`
              return html`
                <article
                  key=${`act-${key}`}
                  className="pb-mod pb-mod--addon-in"
                  data-testid=${`pb-mod-addon-in-${addon.runId}-${addon.installationId}`}
                  data-dimmed=${moduleDimmed(key) ? 'true' : 'false'}
                  data-pulsed=${reachedModules.has(key) ? 'true' : 'false'}
                >
                  <header className="pb-mod-head">
                    <span className="pb-mod-tag">ACT</span>
                    <span className="pb-mod-name mono" title=${key}>${addon.installationId}</span>
                    <span className="pb-mod-dir mono">${addon.runId}</span>
                  </header>
                  <div className="pb-jack-col pb-jack-col--in">
                    ${renderInJackRow(`${key}.in.refresh`, 'REFR', 'addon')}
                    ${addon.actions.map((act) =>
                      renderInJackRow(`${key}.in.act:${act}`, `ACT:${act}`, 'addon'),
                    )}
                  </div>
                </article>
              `
            })}
          </div>
        </div>

        <div className="pb-rail pb-rail--bot" aria-hidden="true">
          <span className="pb-screw"></span>
          <span className="pb-rail-label mono">
            ${draft ? `${draft.id} · ${goalScope.visibleCables.length} PATCHED` : 'STANDBY'}
          </span>
          <span className="pb-screw"></span>
        </div>
      </div>
    </section>
  `
}
