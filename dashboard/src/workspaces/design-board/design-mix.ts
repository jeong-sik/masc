/** Deterministic Mixing Desk ("섞는 책상") for taking facets from a pinned donor draft and tweaking tokens. */

import { useEffect, useRef, useState, type ChangeEvent } from 'react'
import './design-mix.css'
import { html } from '../../lib/html'
import {
  FACETS,
  type Draft,
  type Facet,
  type MixApplied,
  type MixPromiseLine,
  type MixTokenLine,
  type MixTokenOrigin,
} from './design-answers'
import type { Board } from './design-board'
import type { MixAmendEntry, MixFields } from './design-line'
import type { Design } from './design-store'

export const MIX_FACET_LABELS: Readonly<Record<Facet, string>> = {
  colour: '색',
  type: '글자',
  scale: '크기',
  space: '여백',
  shape: '모양',
  motion: '움직임',
}

export const MIX_ORIGIN_LABELS: Readonly<Record<MixTokenOrigin, string>> = {
  base: '원본',
  taken: '가져옴',
  amended: '수정됨',
}

const EMPTY_FACETS: readonly Facet[] = []
const EMPTY_AMEND: readonly MixAmendEntry[] = []
const EMPTY_INPUTS: Readonly<Record<string, string>> = {}

const HEX_COLOUR = /^#(?:[0-9a-f]{3}|[0-9a-f]{4}|[0-9a-f]{6}|[0-9a-f]{8})$/i
const OKLCH_COLOUR =
  /^oklch\(\s*(?:\d+(?:\.\d+)?|\.\d+)%?\s+(?:\d+(?:\.\d+)?|\.\d+)%?\s+(?:\d+(?:\.\d+)?|\.\d+)(?:deg)?(?:\s*\/\s*(?:\d+(?:\.\d+)?|\.\d+)%?)?\s*\)$/i

/** Canonical render identity derived synchronously from drawn shots (matches OCaml Design_studio_mix.render_id_of_drawn). */
export function renderIdOf(draft: Pick<Draft, 'state' | 'shots'>): string | null {
  if (draft.state !== 'drawn' || draft.shots.length === 0) return null
  return [...draft.shots]
    .sort((a, b) => (a.frame < b.frame ? -1 : a.frame > b.frame ? 1 : 0))
    .map(shot => `${shot.frame}:${shot.picture}`)
    .join(',')
}

/** Safe CSS colour swatch preview for hex and oklch token literals. */
export function swatchColorOf(value: string): string | null {
  const trimmed = value.trim()
  if (HEX_COLOUR.test(trimmed) || OKLCH_COLOUR.test(trimmed)) return trimmed
  return null
}

/** Toggles one facet while keeping canonical FACETS order. */
export function toggleFacet(current: readonly Facet[], facet: Facet): readonly Facet[] {
  const has = current.includes(facet)
  const next = has ? current.filter(one => one !== facet) : [...current, facet]
  return FACETS.filter(one => next.includes(one))
}

/** Sets or updates one token override in the ordered amend list. */
export function setAmendEntry(
  current: readonly MixAmendEntry[],
  name: string,
  value: string,
): readonly MixAmendEntry[] {
  const index = current.findIndex(entry => entry.name === name)
  if (index < 0) return [...current, { name, value }]
  if (current[index]?.value === value) return current
  return current.map((entry, at) => (at === index ? { name, value } : entry))
}

/** Removes one token override, restoring its exact post-take value. */
export function clearAmendEntry(
  current: readonly MixAmendEntry[],
  name: string,
): readonly MixAmendEntry[] {
  const next = current.filter(entry => entry.name !== name)
  return next.length === current.length ? current : next
}

/** Keeps only overrides whose token exists in the retained token set (e.g. base tokens after dropping a facet or switching donor). */
export function pruneAmendEntries(
  current: readonly MixAmendEntry[],
  retainedNames: ReadonlySet<string>,
): readonly MixAmendEntry[] {
  const next = current.filter(entry => retainedNames.has(entry.name))
  return next.length === current.length ? current : next
}

export interface MixSelection {
  readonly design: string
  readonly baseDraft: number
  readonly baseRender: string | null
  readonly donorDesign?: string
  readonly donorDraft: number | null
  readonly donorRender: string | null
  readonly facets: readonly Facet[]
  readonly amend: readonly MixAmendEntry[]
  readonly note?: string
}

/** Deterministic selection key used for strict stale-response rejection. */
export function mixSelectionKey(selection: MixSelection): string {
  const canonicalFacets = FACETS.filter(f => selection.facets.includes(f))
  return JSON.stringify([
    selection.design,
    selection.baseDraft,
    selection.baseRender,
    selection.donorDesign ?? selection.design,
    selection.donorDraft,
    selection.donorRender,
    canonicalFacets,
    selection.amend.map(({ name, value }) => [name, value]),
  ])
}

/** Builds the exact operator wire payload for mix_preview and mix_apply. */
export function buildMixPayload(selection: MixSelection & { readonly baseRender: string }): MixFields {
  const { donorDraft, donorRender, donorDesign } = selection
  const donorFields =
    donorDraft !== null && donorRender !== null
      ? {
          ...(donorDesign !== undefined && donorDesign !== selection.design ? { donor_design: donorDesign } : {}),
          donor_draft: donorDraft,
          donor_render: donorRender,
        }
      : {}
  const canonicalFacets =
    donorDraft !== null && donorRender !== null ? FACETS.filter(f => selection.facets.includes(f)) : []
  const trimmedNote = selection.note?.trim() ?? ''
  return {
    design: selection.design,
    base_draft: selection.baseDraft,
    base_render: selection.baseRender,
    ...donorFields,
    facets: canonicalFacets,
    amend: selection.amend,
    ...(trimmedNote !== '' ? { note: trimmedNote } : {}),
  }
}

export interface TokenGroup {
  readonly id: Facet | 'top'
  readonly label: string
  readonly lines: readonly MixTokenLine[]
}

/** Groups token lines in canonical facet order, preserving line order within each group. */
export function groupTokensByFacet(lines: readonly MixTokenLine[]): readonly TokenGroup[] {
  const groups: TokenGroup[] = []
  const topLines = lines.filter(line => line.facet === null)
  if (topLines.length > 0) groups.push({ id: 'top', label: '기본', lines: topLines })
  for (const facet of FACETS) {
    const under = lines.filter(line => line.facet === facet)
    if (under.length > 0) groups.push({ id: facet, label: MIX_FACET_LABELS[facet], lines: under })
  }
  return groups
}

type MixViewState =
  | { readonly kind: 'not_drawn' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly reason: string }
  | {
      readonly kind: 'ready'
      readonly lines: readonly MixTokenLine[]
      readonly promises: readonly MixPromiseLine[]
      readonly order: readonly string[]
      readonly pulledDeps: readonly string[]
      readonly changedNames: readonly string[]
      readonly stayedNames: readonly string[]
      readonly took: Readonly<Partial<Record<Facet, string>>>
    }

export interface DesignMixProps {
  readonly board: Board
  readonly design: Design
  readonly draft: Draft
  readonly initialDonor: number | null
  readonly onCreated: (created: MixApplied) => void | Promise<void>
}

export function DesignMix({ board, design, draft, initialDonor, onCreated }: DesignMixProps) {
  const baseRender = renderIdOf(draft)
  const donors = design.drafts.filter(one => one.n !== draft.n && renderIdOf(one) !== null)
  const [donorDraft, setDonorDraft] = useState<number | null>(() =>
    initialDonor !== null && donors.some(one => one.n === initialDonor) ? initialDonor : null,
  )
  const [facets, setFacets] = useState<readonly Facet[]>(EMPTY_FACETS)
  const [amend, setAmend] = useState<readonly MixAmendEntry[]>(EMPTY_AMEND)
  const [draftInputs, setDraftInputs] = useState<Readonly<Record<string, string>>>(EMPTY_INPUTS)
  const [baseTokenNames, setBaseTokenNames] = useState<ReadonlySet<string> | null>(null)
  const [view, setView] = useState<MixViewState>(() => (baseRender === null ? { kind: 'not_drawn' } : { kind: 'loading' }))
  const [previewError, setPreviewError] = useState<string | null>(null)
  const [applying, setApplying] = useState(false)
  const [applyError, setApplyError] = useState<string | null>(null)

  const selectedDonor = donorDraft === null ? undefined : donors.find(one => one.n === donorDraft)
  const donorNumber = selectedDonor?.n ?? null
  const donorRender = selectedDonor !== undefined ? renderIdOf(selectedDonor) : null
  const effectiveFacets = donorNumber !== null && donorRender !== null ? facets : EMPTY_FACETS

  const generation = useRef(0)
  const activeKey = useRef('')

  const key = mixSelectionKey({
    design: design.design,
    baseDraft: draft.n,
    baseRender,
    donorDraft: donorNumber,
    donorRender,
    facets: effectiveFacets,
    amend,
  })

  const baseIdentity = `${design.design}/${draft.n}`
  const previousBase = useRef(baseIdentity)

  // Reset overrides only when switching to a different base draft (never on initial mount).
  useEffect(() => {
    if (previousBase.current === baseIdentity) return
    previousBase.current = baseIdentity
    setFacets(EMPTY_FACETS)
    setAmend(EMPTY_AMEND)
    setDraftInputs(EMPTY_INPUTS)
    setBaseTokenNames(null)
    setPreviewError(null)
    setApplyError(null)
  }, [baseIdentity])

  useEffect(() => {
    generation.current += 1
    const reqGen = generation.current
    activeKey.current = key
    setApplyError(null)

    if (baseRender === null) {
      setView({ kind: 'not_drawn' })
      setPreviewError(null)
      return
    }

    let active = true
    const isCurrent = () => active && generation.current === reqGen && activeKey.current === key

    setView(prev => (prev.kind === 'ready' || prev.kind === 'loading' ? prev : { kind: 'loading' }))

    const applyFailure = (reason: string) => {
      setPreviewError(reason)
      setView(prev => (prev.kind === 'ready' ? prev : { kind: 'failed', reason }))
    }

    const run = async () => {
      const usePreview = (donorNumber !== null && donorRender !== null) || amend.length > 0
      if (!usePreview) {
        const reply = await board.line.readIfCurrent(
          'foundation',
          { design: design.design, draft: draft.n, render: baseRender },
          isCurrent,
        )
        if (!isCurrent() || reply === null) return
        if (!reply.ok) {
          applyFailure(reply.error)
          return
        }
        setPreviewError(null)
        setBaseTokenNames(new Set(reply.value.lines.map(line => line.name)))
        setView({
          kind: 'ready',
          lines: reply.value.lines,
          promises: reply.value.promises,
          order: reply.value.order,
          pulledDeps: [],
          changedNames: [],
          stayedNames: [],
          took: {},
        })
        return
      }

      const payload = buildMixPayload({
        design: design.design,
        baseDraft: draft.n,
        baseRender,
        donorDraft: donorNumber,
        donorRender,
        facets: effectiveFacets,
        amend,
      })
      const reply = await board.line.readIfCurrent('mix_preview', payload, isCurrent)
      if (!isCurrent() || reply === null) return
      if (!reply.ok) {
        applyFailure(reply.error)
        return
      }
      setPreviewError(null)
      if (effectiveFacets.length === 0) {
        setBaseTokenNames(new Set(reply.value.lines.map(line => line.name)))
      }
      setView({
        kind: 'ready',
        lines: reply.value.lines,
        promises: reply.value.promises,
        order: reply.value.order,
        pulledDeps: reply.value.pulled_deps,
        changedNames: reply.value.changed_names,
        stayedNames: reply.value.stayed_names,
        took: reply.value.took,
      })
    }

    void run()
    return () => { active = false }
  }, [board.line, design.design, draft.n, baseRender, donorNumber, donorRender, effectiveFacets, amend, key])

  const pruneOrphanedOverrides = () => {
    setAmend(prev => {
      if (prev.length === 0) return prev
      return baseTokenNames !== null ? pruneAmendEntries(prev, baseTokenNames) : EMPTY_AMEND
    })
    setDraftInputs(prev => {
      if (Object.keys(prev).length === 0) return prev
      if (baseTokenNames === null) return EMPTY_INPUTS
      const next: Record<string, string> = {}
      for (const [name, value] of Object.entries(prev)) {
        if (baseTokenNames.has(name)) next[name] = value
      }
      return Object.keys(next).length === 0 ? EMPTY_INPUTS : next
    })
  }

  const handleDonorChange = ({ currentTarget: { value } }: ChangeEvent<HTMLSelectElement>) => {
    const next = value === '' ? null : Number(value)
    setDonorDraft(next)
    if (next === null) setFacets(EMPTY_FACETS)
    pruneOrphanedOverrides()
    setApplyError(null)
  }

  const handleToggleFacet = (facet: Facet) => {
    if (donorNumber === null || donorRender === null) return
    const removing = facets.includes(facet)
    setFacets(prev => toggleFacet(prev, facet))
    if (removing) {
      pruneOrphanedOverrides()
    } else {
      const amendedNames = new Set(amend.map(entry => entry.name))
      setDraftInputs(prev => {
        if (Object.keys(prev).length === 0) return prev
        const next: Record<string, string> = {}
        for (const [name, value] of Object.entries(prev)) {
          if (amendedNames.has(name)) next[name] = value
        }
        return Object.keys(next).length === 0 ? EMPTY_INPUTS : next
      })
    }
    setApplyError(null)
  }

  const handleTokenChange = (line: MixTokenLine, nextRaw: string) => {
    setDraftInputs(prev => ({ ...prev, [line.name]: nextRaw }))
    const trimmed = nextRaw.trim()
    if (trimmed === '') return
    if (trimmed === line.post_take_value) {
      setAmend(prev => clearAmendEntry(prev, line.name))
    } else {
      setAmend(prev => setAmendEntry(prev, line.name, trimmed))
    }
  }

  const handleTokenBlur = (line: MixTokenLine) => {
    const raw = draftInputs[line.name]
    if (raw !== undefined && raw.trim() === '') {
      setDraftInputs(prev => {
        const next: Record<string, string> = { ...prev }
        delete next[line.name]
        return next
      })
    }
  }

  const handleTokenReset = (name: string) => {
    setDraftInputs(prev => {
      if (!(name in prev)) return prev
      const next: Record<string, string> = { ...prev }
      delete next[name]
      return next
    })
    setAmend(prev => clearAmendEntry(prev, name))
    setApplyError(null)
  }

  const handleApply = async () => {
    if (applying || baseRender === null || view.kind !== 'ready' || previewError !== null || view.changedNames.length === 0) {
      return
    }
    const reqGen = generation.current
    const reqKey = activeKey.current
    const payload = buildMixPayload({
      design: design.design,
      baseDraft: draft.n,
      baseRender,
      donorDraft: donorNumber,
      donorRender,
      facets: effectiveFacets,
      amend,
    })
    setApplying(true)
    setApplyError(null)
    try {
      const became = await board.line.act('mix_apply', payload)
      if (generation.current !== reqGen || activeKey.current !== reqKey) return
      if (became.kind === 'done') {
        await onCreated(became.value)
        return
      }
      setApplyError(became.say)
    } finally {
      setApplying(false)
    }
  }

  const groups = view.kind === 'ready' ? groupTokensByFacet(view.lines) : []
  const tookEntries =
    view.kind === 'ready'
      ? FACETS.flatMap(facet => {
          const address = view.took[facet]
          return address === undefined ? [] : [`${MIX_FACET_LABELS[facet]}(${address})`]
        })
      : []
  const canApply =
    !applying && baseRender !== null && view.kind === 'ready' && previewError === null && view.changedNames.length > 0

  return html`
    <section className="db-hand db-mix" aria-label="섞는 책상">
      <div className="db-mix-head">
        <span className="db-mix-base">기준 · 시안 ${draft.n}</span>
        <label className="db-mix-donor">
          <span>가져올 시안</span>
          <select aria-label="가져올 시안" value=${donorNumber ?? ''} onChange=${handleDonorChange} disabled=${applying}>
            <option value="">선택 안 함 (직접 수정)</option>
            ${donors.map(one => html`<option key=${one.n} value=${one.n}>시안 ${one.n}</option>`)}
          </select>
        </label>
      </div>

      <div className="db-mix-facets" role="group" aria-label="가져올 요소">
        ${FACETS.map(facet => {
          const pressed = effectiveFacets.includes(facet)
          return html`
            <button
              key=${facet}
              type="button"
              className="db-mix-pill"
              aria-pressed=${pressed}
              disabled=${donorNumber === null || donorRender === null || applying}
              title=${donorNumber === null ? '가져올 시안을 먼저 고르세요' : `${MIX_FACET_LABELS[facet]} 가져오기`}
              onClick=${() => handleToggleFacet(facet)}
            >${MIX_FACET_LABELS[facet]}</button>`
        })}
      </div>

      ${view.kind === 'not_drawn' && html`<p role="status">기준 시안이 아직 그려지지 않아 섞을 수 없습니다.</p>`}
      ${view.kind === 'loading' && html`<p role="status">토대를 읽고 있습니다.</p>`}
      ${view.kind === 'failed' && html`<p role="alert">${view.reason}</p>`}
      ${view.kind === 'ready' && previewError !== null && html`<p role="alert">${previewError}</p>`}

      ${view.kind === 'ready' && html`
        <div className="db-mix-summary" aria-live="polite">
          <span>바뀐 항목 ${view.changedNames.length}개</span>
          <span>의존 순서 ${view.order.length}개</span>
          ${tookEntries.length > 0 && html`<span>가져온 묶음: ${tookEntries.join(', ')}</span>`}
          ${view.pulledDeps.length > 0 && html`<span>함께 가져온 의존 항목: ${view.pulledDeps.join(', ')}</span>`}
          ${view.stayedNames.length > 0 && html`<span>유지된 항목: ${view.stayedNames.join(', ')}</span>`}
        </div>

        ${groups.length === 0
          ? html`<p role="status">이 시안에는 편집할 토대 항목이 없습니다.</p>`
          : html`
            <div className="db-mix-groups">
              ${groups.map(group => html`
                <div key=${group.id} className="db-mix-group">
                  <h3>${group.label}</h3>
                  <ul className="db-mix-list">
                    ${group.lines.map(line => {
                      const shownValue = draftInputs[line.name] ?? line.value
                      const swatch = swatchColorOf(shownValue)
                      const isAmended = line.origin === 'amended' || amend.some(entry => entry.name === line.name)
                      return html`
                        <li key=${line.name} className="db-mix-row">
                          <div className="db-mix-row-top">
                            <span className="db-mix-name">${line.name}</span>
                            <span className="db-mix-origin" data-origin=${line.origin}>${MIX_ORIGIN_LABELS[line.origin]}</span>
                          </div>
                          <div className="db-mix-editor">
                            ${swatch !== null && html`<i className="db-mix-swatch" aria-hidden="true" style=${{ backgroundColor: swatch }}></i>`}
                            <input
                              type="text"
                              className="db-mix-input"
                              aria-label=${`${line.name} 값`}
                              value=${shownValue}
                              disabled=${applying}
                              onChange=${(event: ChangeEvent<HTMLInputElement>) => handleTokenChange(line, event.currentTarget.value)}
                              onBlur=${() => handleTokenBlur(line)}
                            />
                            ${isAmended && html`
                              <button
                                type="button"
                                className="db-mix-reset"
                                aria-label=${`${line.name} 되돌리기`}
                                disabled=${applying}
                                onClick=${() => handleTokenReset(line.name)}
                              >되돌리기</button>`}
                          </div>
                          ${(line.because !== null || line.dark !== null || line.deps.length > 0) && html`
                            <div className="db-mix-meta">
                              ${line.dark !== null && html`<span>다크: ${line.dark}</span>`}
                              ${line.because !== null && html`<span>까닭: ${line.because}</span>`}
                              ${line.deps.length > 0 && html`<span>의존: ${line.deps.join(', ')}</span>`}
                            </div>`}
                        </li>`
                    })}
                  </ul>
                </div>`)}
            </div>`}

        ${view.promises.length > 0 && html`
          <div className="db-mix-promises">
            <strong>유지 약속 (${view.promises.length})</strong>
            <ul>
              ${view.promises.map(promise => html`<li key=${promise.key}>${promise.text}</li>`)}
            </ul>
          </div>`}
      `}

      ${applyError !== null && html`<p role="alert">${applyError}</p>`}

      <div className="db-mix-footer">
        <button type="button" className="db-key" disabled=${!canApply} onClick=${() => { void handleApply() }}>
          ${applying ? '새 시안 만드는 중…' : '새 시안으로 만들기'}
        </button>
      </div>
    </section>`
}
