/**
 * Applying a template whose card binds its outputs to a chosen installation (`chosen_installation`).
 *
 * The template's cables from Lane Add-on outputs name the installation it was written against, so
 * they are examples. The operator picks one running installation; each of its outputs may take the
 * cable the template runs into a group it carries, share that group with another output, or stay
 * unconnected. The template's other cables stay as they are.
 */

import { useEffect, useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { isEpochCurrent } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { readLaneAddons } from '../runtime/addon-address'
import { isServingWorker, LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from '../runtime/types'
import {
  nextUniqueSlug, parseInJack, parseOutJack, validatePatchSlug,
  type PatchbayAddonPort, type PatchbayCable, type PatchbayPatch,
} from './patchbay-model'
import type { PatchbayPreset } from './patchbay-presets'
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
    return [{ id: decl.id, key, outputs }]
  })
}

type Installation = ReturnType<typeof runningInstallations>[number]

const fromAddonOutput = (cable: PatchbayCable): boolean => {
  const from = parseOutJack(cable.fromJack)
  return from?.owner.kind === 'addon' && from.port.kind === 'addon_output'
}

// Destinations and cable policies come from the template: its cables from a Lane Add-on output
// into the dispatch_one input of a group it carries. An output the template names starts on its
// cable's group; a group chosen for another output takes the first cable into it.
function templateSlots(preset: PatchbayPreset) {
  return preset.patch.cables.flatMap(cable => {
    const from = parseOutJack(cable.fromJack)
    const to = parseInJack(cable.toJack)
    if (from?.owner.kind !== 'addon' || from.port.kind !== 'addon_output'
      || to?.target.kind !== 'group' || to.port.kind !== 'group_dispatch_one') return []
    const groupId = to.target.id
    const group = preset.groups.find(item => item.id === groupId)
    return group ? [{ group, cable, id: from.port.outputId }] : []
  })
}

type Selection = { installation: string; routes: ReadonlyMap<string, string> }

function bindOutputs(preset: PatchbayPreset, installation: Installation | undefined, routes: Selection['routes']) {
  const slots = templateSlots(preset)
  const choices = slots.flatMap((slot, index) =>
    slots.findIndex(other => other.group.id === slot.group.id) === index ? [slot.group] : [])
  const used = new Set<string>()
  const cables: PatchbayCable[] = []
  const rows = (installation?.outputs ?? []).map(({ jack, id }) => {
    const selected = routes.get(jack) ?? slots.find(slot => slot.id === id)?.group.id
    const slot = slots.find(item => item.group.id === selected)
    if (slot) {
      const slug = validatePatchSlug(id) && !used.has(id) ? id : nextUniqueSlug(slot.cable.id, used)
      used.add(slug)
      cables.push({ ...slot.cable, fromJack: jack, id: slug })
    }
    return { jack, id, group: slot?.group.id ?? '' }
  })
  const groups = preset.groups.filter(group => rows.some(row => row.group === group.id))
  const kept = preset.patch.cables.filter(cable => !fromAddonOutput(cable))
  const patch: PatchbayPatch | null = cables.length
    ? { ...preset.patch, cables: [...kept, ...cables], enabled: false, operatorAuthority: false }
    : null
  return { choices, rows, groups, patch }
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
              <select className="pb-select" disabled=${saving || stale} value=${row.group}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                  if (!selection || !installation) return
                  const routes = new Map(selection.routes).set(row.jack, e.currentTarget.value)
                  // An assignment belongs to the group, even when several outputs share it.
                  const next = bindOutputs(preset, installation, routes)
                  retainAssignments(new Set(next.groups.map(group => group.id)))
                  setSelection({ ...selection, routes })
                }}>
                <option value="">연결 안 함</option>
                ${binding.choices.map(group => html`<option key=${group.id} value=${group.id}>${group.name} · ${group.id}</option>`)}
              </select>
            </label>
          `)}
          <p className="pb-sheet-sub">출력을 하나 이상 연결하세요. 일반 패치로 꺼진 채 저장합니다.
            개인 Keeper는 초대를 받지 못합니다. 운영자 Keeper와 기존 배선을 확인한 뒤 켜세요.</p>
          <p className="pb-sheet-sub">설치 두 곳이 같은 이름의 도구를 한 Keeper에게 내보이면 그 도구는 빠집니다.
            수신자마다 한 설치의 도구만 보이게 설정하세요.</p>
        `}
      ${stale && html`<p role="status">설치 상태를 다시 읽어야 적용할 수 있습니다.</p>`}
      ${!loading && (stale || !payload) && html`<button className="pb-btn" type="button" disabled=${saving}
        onClick=${() => void readLaneAddons('manual')}>설치 다시 읽기</button>`}
    </section>
  `
  return { ...binding, controls, stale, stillCurrent }
}
