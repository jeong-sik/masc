/**
 * The providers and models of a runtime file as rows, not thousands of
 * inputs. A model row names the providers that serve it, its context, what it
 * reads and makes beyond text, and where routing uses it. A provider row
 * names how many models it serves. A row opens a drawer with that entity's
 * fields. Rows read the field's `entity` and the runtime document only, never
 * a key name.
 */

import { type KeyboardEvent as ReactKeyboardEvent, type ReactNode, type RefObject, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { Plus, X } from 'lucide-react'
import type { ConfigFieldSpec as ConfigField } from '../../api/config-schema'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { useRuntimeResolved } from '../keepers/keeper-runtime-resolved'
import { formatCompactNumber } from '../runtime/types'
import { type CatalogKey, catalogRows, type DrawerPart, type ModelRow, modelInUse } from './settings-catalog-rows'
import { fieldGroupOf } from './settings-field-groups'
import './settings-catalog.css'

export { type CatalogKey, catalogKeyOf } from './settings-catalog-rows'

type ModelFilter = 'used' | 'all'

interface CatalogProps {
  readonly fields: readonly ConfigField[]
  readonly openKey: CatalogKey | null
  readonly onOpen: (key: CatalogKey | null) => void
  readonly stagedKeys: ReadonlySet<string>
  readonly renderFields: (fields: readonly ConfigField[], label: string) => ReactNode
  /** The id of the control `renderFields` draws for a field. */
  readonly controlIdOf: (fullKey: string) => string
}

const DRAWER_ID = 'settings-catalog-drawer'

function RowMarks({ changed, staged }: { readonly changed: number; readonly staged: number }) {
  return html`
    ${changed > 0 && html`<span className="set-pill set-pill--changed">기본값과 다름 ${changed}</span>`}
    ${staged > 0 && html`<span className="set-pill set-pill--staged">저장 전 ${staged}</span>`}
  `
}

function Drawer({ title, parts, stagedKeys, renderFields, controlIdOf, headingRef, onClose }: {
  readonly title: string
  readonly parts: readonly DrawerPart[]
  readonly stagedKeys: ReadonlySet<string>
  readonly renderFields: CatalogProps['renderFields']
  readonly controlIdOf: CatalogProps['controlIdOf']
  readonly headingRef: RefObject<HTMLHeadingElement | null>
  readonly onClose: () => void
}) {
  const [revealed, setRevealed] = useState<ReadonlySet<string>>(() => new Set())
  // The 「옵션 추가」 button leaves once its field shows, so focus moves on to
  // that field's control. A read-only control cannot take it; the heading does.
  const revealedNow = useRef<string | null>(null)
  useLayoutEffect(() => {
    const key = revealedNow.current
    if (key === null) return
    revealedNow.current = null
    const control = document.getElementById(controlIdOf(key))
    if (control && !control.matches(':disabled')) control.focus()
    else headingRef.current?.focus()
  }, [revealed, controlIdOf, headingRef])
  const reveal = (fullKey: string) => {
    revealedNow.current = fullKey
    setRevealed((prev) => new Set([...prev, fullKey]))
  }
  const onKeyDown = (event: ReactKeyboardEvent) => {
    if (!isDismissEscape(event)) return
    event.stopPropagation()
    onClose()
  }
  return html`
    <aside id=${DRAWER_ID} className="set-drawer" aria-labelledby="settings-drawer-title" onKeyDown=${onKeyDown} data-testid="settings-drawer">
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
                    onClick=${() => reveal(field.full_key)}>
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

/** Why the model list cannot tell used from unused models. */
function UsageNote() {
  const resolved = useRuntimeResolved()
  switch (resolved.kind) {
    case 'value':
      return resolved.data.exact_lanes.state === 'read'
        ? null
        : html`<p className="set-summary-note">Exact lane 을 읽지 못해 모든 모델을 보여 줍니다: ${resolved.data.exact_lanes.reason}</p>`
    case 'loading':
      return html`<p className="set-summary-note">쓰는 곳을 불러오는 중입니다. 지금은 모든 모델을 보여 줍니다.</p>`
    case 'failed':
      return html`<p className="set-summary-note" role="alert">쓰는 곳을 읽지 못해 모든 모델을 보여 줍니다: ${resolved.error.message}</p>`
    case 'absent':
    case 'unreported':
      return html`<p className="set-summary-note">쓰는 곳을 알 수 없어 모든 모델을 보여 줍니다${resolved.reason ? `: ${resolved.reason}` : ''}</p>`
  }
}

export function SettingsCatalog({ fields, openKey, onOpen, stagedKeys, renderFields, controlIdOf }: CatalogProps) {
  const resolved = useRuntimeResolved()
  const resolvedData = resolved.kind === 'value' ? resolved.data : null
  const { models, providers } = useMemo(
    () => catalogRows(fields, resolvedData, stagedKeys),
    [fields, resolvedData, stagedKeys],
  )
  const [chosenFilter, setChosenFilter] = useState<ModelFilter>('used')
  // The row a person last closed stays drawn so focus has a place to return.
  const [kept, setKept] = useState<CatalogKey | null>(null)
  // Without the runtime document or its Exact lanes no model is known to be
  // unused, so every model shows.
  const usageKnown = resolvedData !== null && resolvedData.exact_lanes.state === 'read'
  const filter: ModelFilter = usageKnown ? chosenFilter : 'all'
  // A model someone changed shows beside the used ones, so the list never
  // hides a change.
  const usedOrChanged = (row: ModelRow) => modelInUse(row) || row.changed > 0 || row.staged > 0
  const shownModels = filter === 'all'
    ? models
    : models.filter((row) => usedOrChanged(row) || row.key === openKey || row.key === kept)
  const open = openKey === null ? null : [...models, ...providers].find((row) => row.key === openKey) ?? null

  const rowRefs = useRef(new Map<CatalogKey, HTMLButtonElement>())
  const rowRef = (key: CatalogKey) => (element: HTMLButtonElement | null) => {
    if (element === null) return
    rowRefs.current.set(key, element)
    return () => { rowRefs.current.delete(key) }
  }
  const headingRef = useRef<HTMLHeadingElement | null>(null)
  // Only a row click moves focus into the drawer. A drawer the page opened to
  // reach a field, or one drawn again after a search clears, leaves focus
  // where it is.
  const focusDrawer = useRef(false)
  useLayoutEffect(() => {
    if (!focusDrawer.current) return
    focusDrawer.current = false
    headingRef.current?.focus()
  }, [openKey])

  const close = () => {
    const key = openKey
    if (key === null) return
    setKept(key)
    rowRefs.current.get(key)?.focus()
    onOpen(null)
  }
  // A row opens its drawer and, pressed again, closes it.
  const toggleRow = (key: CatalogKey) => {
    if (key === openKey) {
      close()
      return
    }
    focusDrawer.current = true
    onOpen(key)
  }
  const rowState = (key: CatalogKey) => key === openKey
    ? { 'aria-expanded': 'true', 'aria-controls': DRAWER_ID }
    : { 'aria-expanded': 'false' }
  const chooseFilter = (next: ModelFilter) => {
    setKept(null)
    setChosenFilter(next)
  }

  return html`
    <div className="set-catalog" data-testid="settings-catalog" data-drawer-open=${open !== null ? 'true' : undefined}>
      <div className="set-catalog-lists">
      <section className="set-catalog-part" aria-labelledby="settings-catalog-models">
        <div className="set-catalog-head">
          <h3 id="settings-catalog-models">모델</h3>
          ${usageKnown && html`
            <${SegmentedControl}
              ariaLabel="모델 거르기"
              value=${filter}
              onChange=${chooseFilter}
              options=${[
                { value: 'used', label: `쓰거나 바꾼 모델 ${models.filter(usedOrChanged).length}`, testId: 'settings-catalog-used' },
                { value: 'all', label: `전체 ${models.length}`, testId: 'settings-catalog-all' },
              ]}
            />
          `}
        </div>
        <${UsageNote} />
        <ul className="set-catalog-rows">
          ${shownModels.map((row) => html`
            <li key=${row.key} data-catalog-row=${row.key}>
              <button type="button" className="set-catalog-row" data-catalog-key=${row.key} ref=${rowRef(row.key)}
                ...${rowState(row.key)} onClick=${() => toggleRow(row.key)}>
                <span className="mono set-catalog-name">${row.id}</span>
                <span className="set-catalog-providers">${row.providers.join(', ')}</span>
                ${row.context !== null && html`<span className="mono tnum" title="컨텍스트">${formatCompactNumber(row.context)}</span>`}
                ${row.imageInput && html`<span className="set-pill">이미지 읽기</span>`}
                ${row.imageOutput && html`<span className="set-pill">이미지 만들기</span>`}
                ${row.usage.kind === 'known' && row.usage.isDefault && html`<span className="set-pill">기본 runtime</span>`}
                ${row.usage.kind === 'known' && row.usage.lanes > 0 && html`<span className="set-catalog-use">lane ${row.usage.lanes}</span>`}
                ${row.usage.kind === 'known' && row.usage.media && html`<span className="set-catalog-use">미디어</span>`}
                <${RowMarks} changed=${row.changed} staged=${row.staged} />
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
              <button type="button" className="set-catalog-row" data-catalog-key=${row.key} ref=${rowRef(row.key)}
                ...${rowState(row.key)} onClick=${() => toggleRow(row.key)}>
                <span className="set-catalog-name">${row.title}</span>
                <span className="mono set-catalog-providers">${row.id}</span>
                ${row.models.kind === 'known' && html`<span className="set-catalog-use">모델 ${row.models.count}</span>`}
                <${RowMarks} changed=${row.changed} staged=${row.staged} />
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
          controlIdOf=${controlIdOf}
          headingRef=${headingRef}
          onClose=${close}
        />
      `}
    </div>
  `
}
