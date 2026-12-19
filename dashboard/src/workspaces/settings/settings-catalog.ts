/**
 * The providers and models of a runtime file as rows, not thousands of
 * inputs. A model row names the providers that serve it, its context, what it
 * reads and makes beyond text, and where routing uses it. A provider row
 * names how many models it serves. A row opens a drawer with that entity's
 * fields. Rows read the field's `entity` and the runtime document only, never
 * a key name.
 */

import { type KeyboardEvent as ReactKeyboardEvent, type ReactNode, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { Plus, X } from 'lucide-react'
import type { ConfigFieldSpec as ConfigField } from '../../api/config-schema'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { html } from '../../lib/html'
import { useRuntimeResolved } from '../keepers/keeper-runtime-resolved'
import { formatCompactNumber, type RuntimeResolvedPayload } from '../runtime/types'
import { changedFieldCount, fieldGroupOf } from './settings-field-groups'
import './settings-catalog.css'

export type CatalogKey = `model:${string}` | `provider:${string}`

/** The row a field's drawer belongs to. A binding opens with its model. */
export function catalogKeyOf(field: ConfigField): CatalogKey | null {
  const meta = field.entity
  if (meta === null) return null
  switch (meta.entity.kind) {
    case 'model': return `model:${meta.entity.id}`
    case 'binding': return `model:${meta.entity.model}`
    case 'provider': return `provider:${meta.entity.id}`
    case 'lane':
    case 'exact_lane':
    case 'addon_lane':
    case 'ssh_pool':
    case 'section':
      return null
  }
}

interface DrawerPart {
  readonly label: string
  readonly fields: readonly ConfigField[]
}

interface ModelRow {
  readonly key: CatalogKey
  readonly id: string
  readonly providers: readonly string[]
  readonly parts: readonly DrawerPart[]
  readonly changed: number
  readonly context: number | null
  readonly imageInput: boolean
  readonly imageOutput: boolean
  readonly lanes: number
  readonly isDefault: boolean
}

interface ProviderRow {
  readonly key: CatalogKey
  readonly id: string
  readonly title: string
  readonly parts: readonly DrawerPart[]
  readonly changed: number
  readonly models: number
}

/** A runtime id is its binding's key, `<provider>.<model>`
 *  (`Runtime_schema.binding_key`). */
function runtimeIdOf(provider: string, model: string): string {
  return `${provider}.${model}`
}

function push<K, V>(map: Map<K, V[]>, key: K, value: V) {
  const list = map.get(key)
  if (list) list.push(value)
  else map.set(key, [value])
}

export function catalogRows(
  fields: readonly ConfigField[],
  resolved: RuntimeResolvedPayload | null,
): { readonly models: readonly ModelRow[]; readonly providers: readonly ProviderRow[] } {
  const modelFields = new Map<string, ConfigField[]>()
  const bindingFields = new Map<string, Map<string, ConfigField[]>>()
  const providerFields = new Map<string, ConfigField[]>()
  const providerTitles = new Map<string, string>()
  for (const field of fields) {
    const meta = field.entity
    if (meta === null) continue
    const entity = meta.entity
    switch (entity.kind) {
      case 'model':
        push(modelFields, entity.id, field)
        break
      case 'binding': {
        const byProvider = bindingFields.get(entity.model) ?? new Map<string, ConfigField[]>()
        push(byProvider, entity.provider, field)
        bindingFields.set(entity.model, byProvider)
        providerTitles.set(entity.provider, meta.title)
        break
      }
      case 'provider':
        push(providerFields, entity.id, field)
        providerTitles.set(entity.id, meta.title)
        break
      case 'lane':
      case 'exact_lane':
      case 'addon_lane':
      case 'ssh_pool':
      case 'section':
        break
    }
  }
  const runtimes = new Map((resolved?.runtimes ?? []).map((runtime) => [runtime.id, runtime]))
  const defaultRuntimeId = resolved?.default_runtime?.id ?? null
  const modelIds = [...new Set([...modelFields.keys(), ...bindingFields.keys()])]
  const models = modelIds.map((id): ModelRow => {
    const byProvider = bindingFields.get(id) ?? new Map<string, ConfigField[]>()
    const providers = [...byProvider.keys()].sort()
    const runtimeIds = new Set(providers.map((provider) => runtimeIdOf(provider, id)))
    const served = [...runtimeIds].flatMap((runtimeId) => runtimes.get(runtimeId) ?? [])
    const parts: DrawerPart[] = [
      { label: '모델', fields: modelFields.get(id) ?? [] },
      ...providers.map((provider) => ({
        label: `${providerTitles.get(provider) ?? provider} 연결`,
        fields: byProvider.get(provider) ?? [],
      })),
    ]
    return {
      key: `model:${id}`,
      id,
      providers: providers.map((provider) => providerTitles.get(provider) ?? provider),
      parts,
      changed: parts.reduce((sum, part) => sum + changedFieldCount(part.fields), 0),
      context: served.length > 0 ? Math.max(...served.map((runtime) => runtime.effective_max_context)) : null,
      imageInput: served.some((runtime) => runtime.supports_image_input === true),
      imageOutput: served.some((runtime) => runtime.supports_image_output === true),
      lanes: (resolved?.lanes ?? []).filter((lane) => lane.runtime_ids.some((runtimeId) => runtimeIds.has(runtimeId))).length,
      isDefault: defaultRuntimeId !== null && runtimeIds.has(defaultRuntimeId),
    }
  })
  const modelsPerProvider = new Map<string, number>()
  for (const byProvider of bindingFields.values()) {
    for (const provider of byProvider.keys()) modelsPerProvider.set(provider, (modelsPerProvider.get(provider) ?? 0) + 1)
  }
  const providers = [...providerFields.keys()].map((id): ProviderRow => {
    const own = providerFields.get(id) ?? []
    return {
      key: `provider:${id}`,
      id,
      title: providerTitles.get(id) ?? id,
      parts: [{ label: '프로바이더', fields: own }],
      changed: changedFieldCount(own),
      models: modelsPerProvider.get(id) ?? 0,
    }
  })
  // Rows a person changed come first, then by name.
  const byChangedThenId = (a: { changed: number; id: string }, b: { changed: number; id: string }) =>
    (b.changed > 0 ? 1 : 0) - (a.changed > 0 ? 1 : 0) || a.id.localeCompare(b.id)
  return { models: [...models].sort(byChangedThenId), providers: [...providers].sort(byChangedThenId) }
}

function modelInUse(row: ModelRow): boolean {
  return row.isDefault || row.lanes > 0
}

type ModelFilter = 'used' | 'all'

interface CatalogProps {
  readonly fields: readonly ConfigField[]
  readonly openKey: CatalogKey | null
  readonly onOpen: (key: CatalogKey | null) => void
  readonly stagedKeys: ReadonlySet<string>
  readonly renderFields: (fields: readonly ConfigField[], label: string) => ReactNode
}

function ChangedMark({ count }: { readonly count: number }) {
  return count > 0 ? html`<span className="set-pill set-pill--changed">기본값과 다름 ${count}</span>` : null
}

function Drawer({ title, parts, stagedKeys, renderFields, onClose }: {
  readonly title: string
  readonly parts: readonly DrawerPart[]
  readonly stagedKeys: ReadonlySet<string>
  readonly renderFields: CatalogProps['renderFields']
  readonly onClose: () => void
}) {
  const [revealed, setRevealed] = useState<ReadonlySet<string>>(() => new Set())
  const headingRef = useRef<HTMLHeadingElement>(null)
  // The drawer takes focus when it opens. When the page opened it to reach a
  // field, the page's own layout effect runs after this one and moves focus
  // on to that field.
  useLayoutEffect(() => {
    headingRef.current?.focus()
  }, [])
  const onKeyDown = (event: ReactKeyboardEvent) => {
    if (event.key === 'Escape') {
      event.stopPropagation()
      onClose()
    }
  }
  return html`
    <aside className="set-drawer" aria-labelledby="settings-drawer-title" onKeyDown=${onKeyDown} data-testid="settings-drawer">
      <header className="set-drawer-head">
        <h3 id="settings-drawer-title" className="mono" tabIndex=${-1} ref=${headingRef}>${title}</h3>
        <button type="button" className="btn-ghost" aria-label="닫기" onClick=${onClose}>
          <${X} size=${16} aria-hidden="true" />
        </button>
      </header>
      ${parts.map((part) => {
        const shown = part.fields.filter((field) =>
          fieldGroupOf(field) !== 'optional' || revealed.has(field.full_key) || stagedKeys.has(field.full_key))
        const options = part.fields.filter((field) => !shown.includes(field))
        if (shown.length === 0 && options.length === 0) return null
        return html`
          <section key=${part.label} className="set-drawer-part">
            <h4>${part.label}</h4>
            ${shown.length > 0 && renderFields(shown, `${title} ${part.label}`)}
            ${options.length > 0 && html`
              <div className="set-drawer-options" role="group" aria-label="옵션 추가">
                ${options.map((field) => html`
                  <button key=${field.full_key} type="button" className="btn-ghost set-drawer-option"
                    onClick=${() => setRevealed((prev) => new Set([...prev, field.full_key]))}>
                    <${Plus} size=${12} aria-hidden="true" />${field.label || field.key}
                  </button>
                `)}
              </div>
            `}
          </section>
        `
      })}
    </aside>
  `
}

export function SettingsCatalog({ fields, openKey, onOpen, stagedKeys, renderFields }: CatalogProps) {
  const resolved = useRuntimeResolved()
  const resolvedData = resolved.kind === 'value' ? resolved.data : null
  const { models, providers } = useMemo(() => catalogRows(fields, resolvedData), [fields, resolvedData])
  const [filter, setFilter] = useState<ModelFilter>('used')
  const used = models.filter(modelInUse)
  const shownModels = filter === 'all' ? models : used
  const open = openKey === null ? null : [...models, ...providers].find((row) => row.key === openKey) ?? null

  const close = () => {
    const key = openKey
    onOpen(null)
    if (key !== null) document.querySelector<HTMLButtonElement>(`[data-catalog-key="${CSS.escape(key)}"]`)?.focus()
  }

  return html`
    <div className="set-catalog" data-testid="settings-catalog" data-drawer-open=${open !== null ? 'true' : undefined}>
      <div className="set-catalog-lists">
      <section className="set-catalog-part" aria-labelledby="settings-catalog-models">
        <div className="set-catalog-head">
          <h3 id="settings-catalog-models">모델</h3>
          <${SegmentedControl}
            ariaLabel="모델 거르기"
            value=${filter}
            onChange=${setFilter}
            options=${[
              { value: 'used', label: `쓰는 모델 ${used.length}`, testId: 'settings-catalog-used' },
              { value: 'all', label: `전체 ${models.length}`, testId: 'settings-catalog-all' },
            ]}
          />
        </div>
        ${resolved.kind === 'loading' && html`<p className="set-summary-note">쓰는 곳을 불러오는 중…</p>`}
        <ul className="set-catalog-rows">
          ${shownModels.map((row) => html`
            <li key=${row.key} data-catalog-row=${row.key}>
              <button type="button" className="set-catalog-row" data-catalog-key=${row.key}
                aria-expanded=${openKey === row.key ? 'true' : 'false'} onClick=${() => onOpen(row.key)}>
                <span className="mono set-catalog-name">${row.id}</span>
                <span className="set-catalog-providers">${row.providers.join(', ')}</span>
                ${row.context !== null && html`<span className="mono tnum" title="컨텍스트">${formatCompactNumber(row.context)}</span>`}
                ${row.imageInput && html`<span className="set-pill">이미지 읽기</span>`}
                ${row.imageOutput && html`<span className="set-pill">이미지 만들기</span>`}
                ${row.isDefault && html`<span className="set-pill">기본 runtime</span>`}
                ${row.lanes > 0 && html`<span className="set-catalog-use">lane ${row.lanes}</span>`}
                <${ChangedMark} count=${row.changed} />
              </button>
            </li>
          `)}
        </ul>
      </section>
      <section className="set-catalog-part" aria-labelledby="settings-catalog-providers">
        <div className="set-catalog-head"><h3 id="settings-catalog-providers">프로바이더</h3></div>
        <ul className="set-catalog-rows">
          ${providers.map((row) => html`
            <li key=${row.key} data-catalog-row=${row.key}>
              <button type="button" className="set-catalog-row" data-catalog-key=${row.key}
                aria-expanded=${openKey === row.key ? 'true' : 'false'} onClick=${() => onOpen(row.key)}>
                <span className="set-catalog-name">${row.title}</span>
                <span className="mono set-catalog-providers">${row.id}</span>
                <span className="set-catalog-use">모델 ${row.models}</span>
                <${ChangedMark} count=${row.changed} />
              </button>
            </li>
          `)}
        </ul>
      </section>
      </div>
      ${open !== null && html`
        <${Drawer}
          key=${open.key}
          title=${'title' in open ? open.title : open.id}
          parts=${open.parts}
          stagedKeys=${stagedKeys}
          renderFields=${renderFields}
          onClose=${close}
        />
      `}
    </div>
  `
}
