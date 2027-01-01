/** Every model a person can choose, by the service it is called through, narrowed by what they type. */

import { Fragment, useEffect, useId, useLayoutEffect, useMemo, useRef, useState, type KeyboardEvent, type MouseEvent, type SyntheticEvent } from 'react'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'
import { ShellIcon } from '../../shell/icons'
import { connectRefusalWords } from './connect/connect-refusals'
import { useListings } from './listings'
import { exactModel, groupsFor, indexModels, readTyped, unfitServices, type ModelRow, type MoreRow, type Row } from './model-groups'
import type { ModelSettings, StepUse } from './model-types'
import { useModels } from './models-view'
import type { ModelRef, Wanted } from './step-draft'
import { accountName, modelManner, say, tokenWords } from './words'

/** Moves the list, and not the page around it. The option and the ones beside it come into sight. */
function showIn(list: HTMLElement | null, selector: string): void {
  const option = list?.querySelector(selector)
  if (!list || !option) return
  const frame = list.getBoundingClientRect()
  const { top, bottom, height } = option.getBoundingClientRect()
  if (top - height < frame.top) list.scrollTop -= frame.top - (top - height)
  else if (bottom + height > frame.bottom) list.scrollTop += bottom + height - frame.bottom
}

/** A model, with what pressing it chooses along with it. */
function ModelWords({ row, isPicked }: { readonly row: ModelRow; readonly isPicked: boolean }) {
  const { effort, window, limit } = row.wanted
  const manner = modelManner({ effort })
  const size = row.window === null ? window : Math.min(row.window, limit ?? row.window)
  return html`
    <span className="mdl-option-name">${row.label}${manner && html`${' '}<span className="mdl-step-manner">${resolveCopy(manner)}</span>`}</span>
    <span className="mdl-option-side tnum">
      ${isPicked && html`<${ShellIcon} name="check" size=${13} />`}
      ${(size !== null || !row.isTyped) && html`<span><span className="sr-only">${say('컨텍스트 ', 'context ')}</span>${size === null ? say('모름', 'unknown') : tokenWords(size)}</span>`}
    </span>
  `
}

function MoreWords({ row: { account, listing } }: { readonly row: MoreRow }) {
  const { stored } = useModels()
  const { ko, en } = accountName(stored, account)
  return html`
    <span className="mdl-option-name">${say(`${ko} 계정에서 더 찾기`, `Find more on the ${en}`)}</span>
    <span className="mdl-option-side">${listing?.kind === 'asking'
      ? say('찾는 중입니다', 'Looking')
      : listing && say('찾지 못했습니다', 'Could not look')}</span>
  `
}

/** Why an account gave no list, in lines of their own: what a provider says need not end like a sentence. Empty when it was not asked or has not answered yet. */
function noListWords(stored: ModelSettings, { listing }: MoreRow): readonly string[] {
  if (listing === null || listing.kind === 'asking') return []
  return listing.kind === 'refused'
    ? listing.refusals.map((refusal) => connectRefusalWords(refusal, stored))
    : [listing.message, say('다시 누르면 한 번 더 찾습니다.', 'Press it to look once more.')].filter((line) => line !== '')
}

export interface ModelPickerProps {
  /** Everything the model is wanted for. The list is narrowed to those that can do it. */
  readonly uses: readonly StepUse[]
  /** Whether a size typed after a model whose own is known goes for the order it is put in. */
  readonly takesLimit?: boolean
  readonly isPicked: (service: string, model: string) => boolean
  readonly onPick: (ref: ModelRef, wanted: Wanted) => void
}

/** Only a keyboard choice from the configured catalogue can follow a reorder.
 * A new model with the same name, a changed route or an account reply requires
 * a fresh choice. Ignore usage and standing changes on the same accounts. */
function catalogueChoice(services: ReturnType<typeof indexModels>, row: Row | undefined): string | null {
  if (row?.kind !== 'model' || row.isTyped || row.listed || row.foundOn?.length) return null
  const index = services.find(({ service }) => service.name === row.service)
  const offer = index?.offers.get(row.model)
  if (!index || !offer) return null
  const { service } = index
  if (service.accounts.length === 0 || !service.accounts.every((account) => account.routeRevision)) return null
  return JSON.stringify([
    service.name, service.kind, service.start, service.undecided,
    service.accounts.map(({ name, place, enabled, login, scopeId, routeRevision }) =>
      [name, place, enabled, login, scopeId, routeRevision]),
    offer, row.wanted,
  ])
}

export function ModelPicker({ uses, takesLimit = false, isPicked, onPick }: ModelPickerProps) {
  const { stored, now, isBlocked, fileChanged } = useModels()
  const [query, setQuery] = useState('')
  /**
   * The row the keys are at, by its id: when the list changes, no other model comes under them. `null` until they, the
   * pointer or a search move it: it is at the model that is chosen.
   */
  const [active, setActive] = useState<{
    readonly id: string
    readonly changed: AbortSignal
    readonly revision: string
    readonly options: ReturnType<typeof indexModels> | null
    readonly catalogue: string | null
  } | 'expired' | null>(null)
  const listId = useId()
  const input = useRef<HTMLInputElement>(null)
  const list = useRef<HTMLDivElement>(null)
  const { listings, askForModels } = useListings(isBlocked ? null : stored.revision, fileChanged)
  const services = useMemo(() => indexModels(stored.services, listings), [stored.services, listings])
  const typed = readTyped(services, query)
  const groups = groupsFor(stored, now, services, { typed, uses, takesLimit })
  const rows = groups.flatMap((group) => group.rows)
  const unfit = unfitServices(services, typed.name, uses)
  const activate = (row: Row | undefined, byKey = false) => setActive(row ? {
    id: row.id, changed: fileChanged, revision: stored.revision,
    // Request rows can give way to the answer from their own account.
    options: row.kind === 'more' ? null : services,
    catalogue: byKey ? catalogueChoice(services, row) : null,
  } : null)
  const current = (() => {
    if (!active) return query.trim() === ''
      ? rows.findIndex((row) => row.kind === 'model' && isPicked(row.service, row.model))
      : -1
    if (active === 'expired') return -1
    const at = rows.findIndex((row) => row.id === active.id)
    if (active.catalogue !== null) {
      // A failed read pauses use of a known file. Only evidence of a
      // different file or a changed choice should retire the cursor.
      if (typeof stored.changedRevision === 'string') return -1
      return catalogueChoice(services, rows[at]) === active.catalogue ? at : -1
    }
    if (active.changed.aborted || active.changed !== fileChanged || active.revision !== stored.revision
      || (active.options !== null && active.options !== services)) return -1
    if (at !== -1 || active.options !== null) return at
    const exact = query.trim() === '' ? undefined : exactModel(groups, typed)
    return rows.findIndex((row) => row.kind === 'model' && row.after === active.id
      && (query.trim() === '' || row === exact))
  })()
  useLayoutEffect(() => {
    // After a disappearance, returning to the original settings must not
    // reselect this model or fall back to a different selected option.
    if (active && active !== 'expired' && active.catalogue !== null && current === -1) setActive('expired')
  }, [active, current])

  /** What the accounts said that were asked, the same thing once. A list has only its options read out, so it is told outside of it. */
  const told = [...new Set(groups.flatMap((group) => [...group.rows.flatMap((row) => (row.kind === 'more' ? noListWords(stored, row) : [])), group.note ?? []].flat()))]
  const optionId = (index: number) => `${listId}-${index}`

  // The list opens at the model that is chosen, and the typing goes to the search, unless the editor already
  // asks for something else. On a touch screen the focus would raise the keyboard over the list.
  useEffect(() => {
    showIn(list.current, '[aria-selected="true"]')
    if (input.current?.form?.contains(document.activeElement)) return
    if (matchMedia('(pointer: fine)').matches) input.current?.focus({ preventScroll: true })
  }, [])

  const goTo = (index: number) => {
    const next = Math.max(0, Math.min(index, rows.length - 1))
    activate(rows[next], true)
    showIn(list.current, `#${CSS.escape(optionId(next))}`)
  }
  const press = (row: Row) => {
    if (isBlocked) return
    activate(row)
    if (row.kind === 'more') askForModels(row.account)
    else {
      const listed = row.listed ?? null
      const foundOn = row.foundOn ?? []
      const fromListing = listed !== null || foundOn.length > 0
      if (fromListing && fileChanged.aborted) return
      onPick({
        service: row.service, model: row.model, listed, foundOn,
        ...(fromListing && { listedOn: { revision: stored.revision, changed: fileChanged } }),
      }, row.wanted)
    }
  }
  const onKeyDown = (event: KeyboardEvent) => {
    if (!isUnmodifiedKeyDown(event)) return
    const at = rows[current]
    switch (event.key) {
      case 'ArrowDown':
        event.preventDefault()
        return goTo(current + 1)
      case 'ArrowUp':
        event.preventDefault()
        return goTo(current - 1)
      case 'Enter':
        event.preventDefault()
        if (isBlocked || !at) return
        press(at)
        // The next name is typed in the place of this one.
        if (at.kind === 'model') input.current?.select()
    }
  }

  let index = -1
  return html`
    <div className="mdl-picker">
      <label className="mdl-search">
        <${ShellIcon} name="search" size=${14} />
        <input
          ref=${input}
          type="text"
          role="combobox"
          aria-expanded="true"
          aria-controls=${listId}
          aria-autocomplete="list"
          aria-activedescendant=${current === -1 ? undefined : optionId(current)}
          aria-label=${say('모델 찾기', 'Find a model')}
          placeholder=${say('모델이나 제공자 이름', 'Model or service name')}
          autoComplete="off"
          spellCheck=${false}
          value=${query}
          onChange=${(event: SyntheticEvent<HTMLInputElement>) => {
            const next = event.currentTarget.value
            setQuery(next)
            const search = { typed: readTyped(services, next), uses, takesLimit }
            // A manual name identifies no service, even if a similar model is already in the order.
            activate(exactModel(groupsFor(stored, now, services, search), search.typed))
          }}
          onKeyDown=${onKeyDown}
        />
      </label>
      ${rows.some((row) => row.kind === 'model' && !row.isTyped) && html`
        <div className="mdl-options-columns" aria-hidden="true"><span>${say('모델', 'Model')}</span><span>${say('컨텍스트', 'Context')}</span></div>
      `}
      <div
        ref=${list} id=${listId} className="mdl-options ap-scroll-shadow" role="listbox" aria-label=${say('모델', 'Models')}
        tabIndex=${-1}
        onMouseDown=${(event: MouseEvent) => event.preventDefault() /* The focus stays in the search, where the keys are read. */}
      >
        ${groups.map((group) => html`
          <div key=${group.id} role="group" aria-label=${group.head ?? undefined}>
            ${group.head !== null && html`<div className="mdl-options-head" aria-hidden="true">${group.head}</div>`}
            ${group.rows.map((row) => {
              index += 1
              const at = index
              const picked = row.kind === 'model' && isPicked(row.service, row.model)
              const noList = row.kind === 'more' ? noListWords(stored, row) : []
              return html`
                <${Fragment} key=${row.id}>
                  <div
                    id=${optionId(at)}
                    role="option"
                    className="mdl-option"
                    aria-selected=${picked ? 'true' : 'false'}
                    aria-disabled=${isBlocked ? 'true' : undefined}
                    data-active=${at === current ? 'true' : undefined}
                    data-more=${row.kind === 'more' ? 'true' : undefined}
                    onPointerMove=${() => {
                      if (!isBlocked && at !== current) activate(row.kind === 'model' && row.isTyped ? undefined : row)
                    }}
                    onClick=${() => press(row)}
                  >${row.kind === 'more' ? html`<${MoreWords} row=${row} />` : html`<${ModelWords} row=${row} isPicked=${picked} />`}</div>
                  ${noList.map((line) => html`<p key=${line} className="mdl-options-none">${line}</p>`)}
                <//>
              `
            })}
            ${group.note !== null && html`<p className="mdl-options-none">${group.note}</p>`}
          </div>
        `)}
        ${unfit.map(({ name, label }) => html`
          <p key=${name} className="mdl-options-none">${say(`${label} 제공자의 이 모델은 이 일을 할 수 없습니다.`, `The one of ${label} cannot do this.`)}</p>
        `)}
        ${groups.length === 0 && unfit.length === 0 && html`
          <p className="mdl-options-none">${services.length > 0 && query.trim() === ''
            ? say('사용할 모델 이름을 직접 입력하세요.', 'Enter the name of the model to use.')
            : say('맞는 모델이 없습니다.', 'No model matches.')}</p>
        `}
      </div>
      <div className="sr-only" role="status">${told.map((line) => html`<p key=${line}>${line}</p>`)}</div>
    </div>
  `
}
