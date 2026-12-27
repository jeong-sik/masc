/**
 * Applying a template whose card binds its outputs to a chosen installation (`chosen_installation`).
 *
 * The Add-on installation the template names is an example. The operator picks a running one, which
 * takes its seat wherever the patch names it. Each output of the picked installation may take the
 * place of one of the template's outputs and gets every cable the template runs from there. Several
 * outputs may take one place. The cables of a place no output takes are left out, and so is a group
 * that nothing else in the patch names.
 */

import { useEffect, useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { isEpochCurrent } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { readLaneAddons } from '../runtime/addon-address'
import { isServingWorker, LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from '../runtime/types'
import { moduleAddrKey, splitInJack, splitOutJack } from '../../lib/patchbay-address'
import {
  nextUniqueSlug, parseOutJack, shortJackLabel,
  type PatchbayAddonPort, type PatchbayPatch,
} from '../../patchbay/patchbay-model'
import type { PatchbayPreset } from './patchbay-presets'
import { namedGroupIds } from './patchbay-rack-scope'
import './patchbay-preset-outputs.css'

// The rack also draws jacks inferred from existing cables. Only accept jacks Patchbay reports
// as rung for an applied installation whose worker serves the declared run now.
function runningInstallations(payload: LaneAddonsPayload, addons: readonly PatchbayAddonPort[]) {
  return (payload.configuration?.declarations ?? []).flatMap(decl => {
    if (!decl.enabled || decl.application.kind !== 'applied' || decl.application.instance_id !== decl.instance_id) return []
    const worker = payload.instances.find(instance => instance.instance_id === decl.instance_id)
    if (!worker || !isServingWorker(worker) || worker.run_id !== decl.run_id) return []
    const addon = addons.find(item => item.installationId === decl.id && item.runId === worker.run_id)
    if (!addon) return []
    const outputs = addon.outJacks.flatMap(({ jack, produced }) => {
      const parsed = parseOutJack(jack)
      if (!produced || parsed?.owner.kind !== 'addon' || parsed.port.kind !== 'addon_output'
        || parsed.owner.runId !== addon.runId || parsed.owner.installationId !== decl.id) return []
      const id = parsed.port.outputId
      return addon.outputs.includes(id) ? [{ jack, id }] : []
    })
    if (!outputs.length) return []
    const key = JSON.stringify([worker.instance_id, worker.incarnation, worker.revision, decl.id, outputs.map(o => o.jack).sort()])
    const module = moduleAddrKey({ kind: 'addon', runId: addon.runId, installationId: decl.id })
    return [{ id: decl.id, module, key, outputs }]
  })
}

type Installation = ReturnType<typeof runningInstallations>[number]

/** An Add-on output the template runs cables from: a place for an output of the picked installation. */
interface Place {
  readonly jack: string
  readonly outputId: string
  /** The Add-on module the template names. */
  readonly seat: string
  readonly leadsTo: readonly string[]
}

function placesOf({ patch, groups }: PatchbayPreset): readonly Place[] {
  const groupNameById = new Map(groups.map(group => [group.id, group.name]))
  const places = new Map<string, Place>()
  for (const { fromJack, toJack } of patch.cables) {
    const from = parseOutJack(fromJack)
    if (from?.owner.kind !== 'addon' || from.port.kind !== 'addon_output') continue
    places.set(fromJack, {
      jack: fromJack,
      outputId: from.port.outputId,
      seat: moduleAddrKey(from.owner),
      leadsTo: [...(places.get(fromJack)?.leadsTo ?? []), shortJackLabel(toJack, groupNameById)],
    })
  }
  return [...places.values()]
}

/** `routes` holds the operator's choices: the place each output takes, by jack, or '' for none. */
type Selection = { installation: string; routes: ReadonlyMap<string, string> }

function bindOutputs(preset: PatchbayPreset, installation: Installation | undefined, routes: Selection['routes']) {
  const places = placesOf(preset)
  const rows = (installation?.outputs ?? []).map(({ jack, id }) => {
    const chosen = routes.get(jack)
    return { jack, id, place: places.find(place => chosen === undefined ? place.outputId === id : place.jack === chosen) }
  })
  const seated = (module: string) =>
    installation !== undefined && places.some(place => place.seat === module) ? installation.module : module
  const seatedAll = (modules: readonly string[] = []) => [...new Set(modules.map(seated))]
  const seatedJack = (jack: string) => {
    const module = (splitOutJack(jack) ?? splitInJack(jack))?.module
    return module === undefined ? jack : seated(module) + jack.slice(module.length)
  }
  const used = new Set<string>()
  const cables = preset.patch.cables.flatMap(cable => {
    const sources = places.some(place => place.jack === cable.fromJack)
      ? rows.filter(row => row.place?.jack === cable.fromJack).map(row => row.jack)
      : [seatedJack(cable.fromJack)]
    return sources.map(fromJack => {
      const id = used.has(cable.id) ? nextUniqueSlug(cable.id, used) : cable.id
      used.add(id)
      return { ...cable, id, fromJack, toJack: seatedJack(cable.toJack) }
    })
  })
  const patch: PatchbayPatch = {
    ...preset.patch,
    cables,
    mounted: seatedAll(preset.patch.mounted),
    bays: (preset.patch.bays ?? []).map(bay => ({ ...bay, modules: seatedAll(bay.modules) })),
    enabled: false,
    operatorAuthority: false,
  }
  const named = namedGroupIds(patch)
  const namedByTemplate = namedGroupIds(preset.patch)
  const groups = preset.groups.filter(({ id }) => named.has(id) || !namedByTemplate.has(id))
  const empty = places.filter(place => !rows.some(row => row.place === place))
  return { places, rows, groups, empty, patch: empty.length < places.length ? patch : null }
}

export function usePresetOutputs(
  preset: PatchbayPreset | null,
  addons: readonly PatchbayAddonPort[],
  epoch: number,
  saving: boolean,
  retainAssignments: (groups: ReadonlySet<string>) => void,
) {
  const enabled = preset?.outputBinding === 'chosen_installation'
  const [selection, setSelection] = useState<Selection | null>(null)
  const [ready, setReady] = useState(false)
  useEffect(() => {
    if (!enabled) return
    let active = true
    void readLaneAddons('manual').then(() => { if (active) setReady(true) })
    return () => { active = false; setReady(false); setSelection(null) }
  }, [enabled, epoch])
  const current = useRef({ preset, addons, selection })
  useLayoutEffect(() => { current.current = { preset, addons, selection } }, [preset, addons, selection])
  if (!enabled) return null
  const observed = resourceCache.observeKeepingLastValue<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  const loading = !ready || observed.kind === 'loading'
  const payload = ready && observed.kind === 'value' ? observed.data : null
  const stale = observed.kind === 'value' && observed.stale
  const installations = payload ? runningInstallations(payload, addons) : []
  const installation = installations.find(item => item.key === selection?.installation)
  const binding = bindOutputs(preset, installation, selection?.routes ?? new Map())
  // Each accepted group or Keeper write is durable. A stale read or replacement
  // during that await must stop the remaining writes, even before React renders.
  function stillCurrent(latestAddons?: readonly PatchbayAddonPort[]) {
    const live = current.current
    const latest = resourceCache.peek<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY)
    return !!installation && isEpochCurrent(epoch) && live.preset?.id === preset?.id && live.selection === selection
      && latest?.kind === 'value' && !latest.stale
      && runningInstallations(latest.data, latestAddons ?? live.addons).some(item => item.key === installation.key)
  }
  const controls = html`
    <section className="pb-output-binding" aria-label="Add-on 출력 연결">
      ${loading ? html`<p role="status">실행 중인 설치 확인 중…</p>`
        : !payload ? html`<p role="alert">Add-on 설치 상태를 읽지 못했습니다.</p>`
        : !installations.length ? html`<p role="status">연결할 Add-on 출력이 없습니다. 설치가 켜져 있고 실행 중인지 확인하세요.</p>`
        : html`
          <label>
            <span>설치</span>
            <select className="pb-select" value=${installation?.id ?? ''} disabled=${saving || stale}
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                const selected = installations.find(item => item.id === e.currentTarget.value)
                retainAssignments(new Set())
                setSelection({ installation: selected?.key ?? '', routes: new Map() })
              }}>
              <option value="">설치 선택</option>
              ${installations.map(item => html`<option key=${item.id} value=${item.id}>${item.id}</option>`)}
            </select>
          </label>
          ${selection?.installation && !installation && html`<p role="alert">출력이 바뀌었습니다. 설치를 다시 선택하세요.</p>`}
          ${binding.rows.map(row => html`
            <label key=${row.jack}>
              <code title=${row.jack}>${row.id}</code>
              <select className="pb-select" disabled=${saving || stale} value=${row.place?.jack ?? ''}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                  if (!selection || !installation) return
                  const routes = new Map(selection.routes).set(row.jack, e.currentTarget.value)
                  // An assignment belongs to the group, even when several outputs share it.
                  const next = bindOutputs(preset, installation, routes)
                  retainAssignments(new Set(next.groups.map(group => group.id)))
                  setSelection({ ...selection, routes })
                }}>
                <option value="">연결 안 함</option>
                ${binding.places.map(place => html`
                  <option key=${place.jack} value=${place.jack}>${place.leadsTo.join(', ')} · ${place.outputId} 자리</option>
                `)}
              </select>
            </label>
          `)}
          ${installation && binding.empty.length > 0 && html`
            <p role="status">비어 있는 자리: ${binding.empty.map(place => place.outputId).join(', ')}.
              이 자리에서 나가는 케이블은 저장하지 않습니다. 있어야 할 출력이 안 보이면 설치 설정을 확인하세요.</p>
          `}
          <p className="pb-sheet-sub">출력을 하나 이상 연결하세요. 일반 패치로 꺼진 채 저장합니다.
            개인 Keeper에게는 신호가 가지 않습니다. 운영 Keeper와 기존 배선을 확인한 뒤 켜세요.</p>
          <p className="pb-sheet-sub">설치 두 곳이 같은 이름의 도구를 한 Keeper에게 내보이면 그 도구는 빠집니다.
            수신자마다 한 설치의 도구만 보이게 설정하세요.</p>
        `}
      ${stale && html`<p role="status">설치 상태를 다시 읽어야 적용할 수 있습니다.</p>`}
      ${!loading && (stale || !payload) && html`<button className="pb-btn" type="button" disabled=${saving}
        onClick=${() => void readLaneAddons('manual')}>설치 다시 불러오기</button>`}
    </section>
  `
  return { ...binding, controls, stale, stillCurrent }
}
