import { useEffect, useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { isEpochCurrent } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { ROUTE } from '../../routes/paths'
import { readLaneAddons } from '../runtime/addon-address'
import { radioStudioCandidate } from '../runtime/radio-voices'
import { LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from '../runtime/types'
import {
  nextUniqueSlug, parseInJack, parseOutJack, quoteTomlString, validatePatchSlug,
  type PatchbayAddonPort, type PatchbayCable, type PatchbayPatch,
} from './patchbay-model'
import type { PatchbayPreset } from './patchbay-presets'
import './patchbay-preset-outputs.css'

const prefix = 'studio-'

// The rack also draws jacks inferred from existing cables. Only accept jacks
// reported by Patchbay itself and declared by the running Radio installation.
function studioStations(payload: LaneAddonsPayload, addons: readonly PatchbayAddonPort[]) {
  return (payload.configuration?.declarations ?? []).flatMap(decl => {
    if (!decl.enabled || decl.application.kind !== 'applied' || decl.application.instance_id !== decl.instance_id) return []
    const worker = payload.instances.find(instance => instance.instance_id === decl.instance_id)
    if (!worker || !radioStudioCandidate(worker) || worker.run_id !== decl.run_id) return []
    const addon = addons.find(item => item.installationId === decl.id && item.runId === worker.run_id)
    if (!addon) return []
    const outputs = addon.outJacks.flatMap(({ jack, produced }) => {
      const parsed = parseOutJack(jack)
      if (!produced || parsed?.owner.kind !== 'addon' || parsed.port.kind !== 'addon_output'
        || parsed.owner.runId !== addon.runId || parsed.owner.installationId !== decl.id) return []
      const id = parsed.port.outputId
      return id.startsWith(prefix) && addon.outputs.includes(id) && decl.webhook_outputs?.includes(id)
        ? [{ jack, id }] : []
    })
    if (!outputs.length) return []
    const key = JSON.stringify([worker.instance_id, worker.incarnation, worker.revision, decl.id, outputs.map(o => o.jack).sort()])
    return [{ id: decl.id, key, outputs }]
  })
}

type Station = ReturnType<typeof studioStations>[number]

// Roles, destinations and cable policies come from the shipped template.
// Each installed role may choose a different group, share one, or stay out.
function studioSlots(preset: PatchbayPreset) {
  return preset.patch.cables.flatMap(cable => {
    const from = parseOutJack(cable.fromJack)
    const to = parseInJack(cable.toJack)
    if (from?.owner.kind !== 'addon' || from.port.kind !== 'addon_output'
      || !from.port.outputId.startsWith(prefix) || to?.target.kind !== 'group'
      || to.port.kind !== 'group_dispatch_one') return []
    const groupId = to.target.id
    const group = preset.groups.find(item => item.id === groupId)
    return group ? [{ group, cable, id: from.port.outputId }] : []
  })
}

function stationExample(slots: ReturnType<typeof studioSlots>) {
  return slots.map(({ group, id }) =>
    `[studio.${id.slice(prefix.length)}]\nlabel = ${quoteTomlString(group.name)}`).join('\n\n')
}

type Selection = { station: string; routes: ReadonlyMap<string, string> }

function bindStudioOutputs(preset: PatchbayPreset, station: Station | undefined, routes: Selection['routes']) {
  const slots = studioSlots(preset)
  const used = new Set<string>()
  const cables: PatchbayCable[] = []
  const rows = (station?.outputs ?? []).map(({ jack, id }) => {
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
  const patch: PatchbayPatch | null = cables.length
    ? { ...preset.patch, cables, enabled: false, operatorAuthority: false }
    : null
  return { slots, rows, groups, patch }
}

export function usePresetOutputs(
  preset: PatchbayPreset | null,
  addons: readonly PatchbayAddonPort[],
  epoch: number,
  saving: boolean,
  retainAssignments: (groups: ReadonlySet<string>) => void,
) {
  const enabled = preset?.outputBinding === 'radio-studio'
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
  const stations = payload ? studioStations(payload, addons) : []
  const station = stations.find(item => item.key === selection?.station)
  const binding = bindStudioOutputs(preset, station, selection?.routes ?? new Map())
  // Each accepted group or Keeper write is durable. A stale read or replacement
  // during that await must stop the remaining writes, even before React renders.
  function stillCurrent(latestAddons?: readonly PatchbayAddonPort[]) {
    const live = current.current
    const latest = resourceCache.peek<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY)
    return !!station && isEpochCurrent(epoch) && live.preset?.id === preset?.id && live.selection === selection
      && latest?.kind === 'value' && !latest.stale
      && studioStations(latest.data, latestAddons ?? live.addons).some(item => item.key === station.key)
  }
  const controls = html`
    <section className="pb-output-binding" aria-label="청음실 역할 연결">
      ${loading ? html`<p role="status">실행 중인 방송국 확인 중…</p>`
        : !payload ? html`<p role="alert">방송국 상태를 읽지 못했습니다.</p>`
        : !stations.length ? html`<p role="status">연결할 청음실 출력이 없습니다. 역할 설정과 방송국 실행 상태를 확인하세요.</p>`
        : html`
          <label>
            <span>방송국</span>
            <select className="pb-select" value=${station?.id ?? ''} disabled=${saving || stale}
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                const selected = stations.find(item => item.id === e.currentTarget.value)
                retainAssignments(new Set())
                setSelection({ station: selected?.key ?? '', routes: new Map() })
              }}>
              <option value="">설치 선택</option>
              ${stations.map(item => html`<option key=${item.id} value=${item.id}>${item.id}</option>`)}
            </select>
          </label>
          ${selection?.station && !station && html`<p role="alert">출력이 바뀌었습니다. 방송국을 다시 선택하세요.</p>`}
          ${binding.rows.map(row => html`
            <label key=${row.jack}>
              <code title=${row.jack}>${row.id}</code>
              <select className="pb-select" disabled=${saving || stale} value=${row.group}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                  if (!selection || !station) return
                  const routes = new Map(selection.routes).set(row.jack, e.currentTarget.value)
                  // An assignment belongs to the group, even when several outputs share it.
                  const next = bindStudioOutputs(preset, station, routes)
                  retainAssignments(new Set(next.groups.map(group => group.id)))
                  setSelection({ ...selection, routes })
                }}>
                <option value="">연결 안 함</option>
                ${binding.slots.map(({ group }) => html`<option key=${group.id} value=${group.id}>${group.name} · ${group.id}</option>`)}
              </select>
            </label>
          `)}
          <p className="pb-sheet-sub">출력을 하나 이상 연결하세요. 일반 패치로 꺼진 채 저장합니다.
            개인 Keeper는 초대를 받지 못합니다. 기획을 읽을 수 있는 운영자 Keeper와 기존 배선을 확인한 뒤 켜세요.</p>
          ${payload.instances.filter(radioStudioCandidate).length > 1 && html`
            <p role="status" className="pb-alert">여러 방송국이 실행 중입니다. 같은 Keeper에게 두 방송국의 청음실 도구가
              보이면 이름이 겹쳐 응답할 수 없습니다. 수신자별로 한 곳만 보이게 설정하세요.</p>
          `}
        `}
      ${stale && html`<p role="status">방송국 상태를 다시 확인해야 적용할 수 있습니다.</p>`}
      ${!loading && (stale || !payload) && html`<button className="pb-btn" type="button" disabled=${saving}
        onClick=${() => void readLaneAddons('manual')}>방송국 다시 읽기</button>`}
      <details>
        <summary>station.toml 역할 예시와 청음 믹서 위치</summary>
        <p>필요한 역할을 추가하고 방송국을 다시 설치하세요. 직접 만든 역할도 연결할 수 있습니다.</p>
        <pre>${stationExample(binding.slots)}</pre>
        <p>패치를 켜고 <a href=${'#' + ROUTE.lanesAddons}>Add-ons</a> → 방송국 → 비공개 청음실에서 기획을 시작하세요.
          응답이 끝나면 동의한 발언을 대화 합성으로 청음 믹서에서 들을 수 있습니다.</p>
      </details>
    </section>
  `
  return { ...binding, controls, stale, stillCurrent }
}
