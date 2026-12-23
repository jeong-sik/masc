/** Every model a person can choose, by the service it is called through, narrowed by what they type. */

import { useEffect, useId, useRef, useState, type KeyboardEvent, type MouseEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'
import { ShellIcon } from '../../shell/icons'
import type { ModelOffer, ModelService } from './model-types'
import { useModels } from './models-view'
import { billingWords, say, tokenWords } from './words'
import { resolveCopy } from '../../lib/copy'

interface Option {
  readonly id: string
  readonly service: ModelService
  readonly model: string
  /** `null` for a name a person typed that no service lists. */
  readonly offer: ModelOffer | null
}

interface Group {
  readonly id: string
  readonly head: string
  readonly options: readonly Option[]
}

const plain = (text: string): string => text.toLowerCase().replace(/[-._]/g, '')

function finds(query: string, service: ModelService, model: string): boolean {
  const text = plain(`${model} ${service.name} ${service.label}`)
  return query.split(/\s+/).every((word) => text.includes(plain(word)))
}

function serviceHead(service: ModelService): string {
  const billings = [...new Set(service.accounts.map((account) => account.billing))].map((billing) => resolveCopy(billingWords(billing)))
  const isOff = service.accounts.every((account) => !account.enabled)
  return [service.label, ...billings, ...(isOff ? [say('켜진 계정이 없습니다', 'no account is on')] : [])].join(' · ')
}

const lists = (service: ModelService, model: string): boolean => service.offers.some((offer) => offer.model === model)

/** Whether a service lists a model that cannot do what one is wanted for. */
const listsUnfit = (service: ModelService, model: string, takes: (offer: ModelOffer) => boolean): boolean =>
  service.offers.some((offer) => offer.model === model && !takes(offer))

/** The models that match, and at the end the typed text itself through each service that does not list it: it may still take it. */
function groupsFor(services: readonly ModelService[], query: string, takes: (offer: ModelOffer) => boolean): readonly Group[] {
  const listed = services.flatMap((service): Group[] => {
    const options = service.offers
      .filter((offer) => takes(offer) && finds(query, service, offer.model))
      .map((offer): Option => ({ id: `${service.name}/${offer.model}`, service, model: offer.model, offer }))
    return options.length > 0 ? [{ id: service.name, head: serviceHead(service), options }] : []
  })
  const typed = query.trim()
  const others = services.filter((service) => !lists(service, typed))
  if (typed.length < 2 || /\s/.test(typed) || others.length === 0) return listed
  return [...listed, {
    id: '',
    head: say('목록에 없는 이름으로 부르기', 'Call it by this name'),
    options: others.map((service): Option => ({ id: `?${service.name}`, service, model: typed, offer: null })),
  }]
}

/** Moves the list, and not the page around it. The option and the ones beside it come into sight. */
function showIn(list: HTMLElement | null, selector: string): void {
  const option = list?.querySelector(selector)
  if (!list || !option) return
  const frame = list.getBoundingClientRect()
  const { top, bottom, height } = option.getBoundingClientRect()
  if (top - height < frame.top) list.scrollTop -= frame.top - (top - height)
  else if (bottom + height > frame.bottom) list.scrollTop += bottom + height - frame.bottom
}

export interface ModelPickerProps {
  readonly takes: (offer: ModelOffer) => boolean
  readonly isPicked: (service: string, model: string) => boolean
  readonly onPick: (service: string, model: string) => void
}

export function ModelPicker({ takes, isPicked, onPick }: ModelPickerProps) {
  const { stored } = useModels()
  const [query, setQuery] = useState('')
  /**
   * The row the keys are at, by its id: when the list changes, no other model comes under them. `null` until they, the
   * pointer or a search move it: it is at the model that is chosen.
   */
  const [active, setActive] = useState<string | null>(null)
  const listId = useId()
  const input = useRef<HTMLInputElement>(null)
  const list = useRef<HTMLDivElement>(null)
  const groups = groupsFor(stored.services, query, takes)
  const options = groups.flatMap((group) => group.options)
  const unfit = stored.services.filter((service) => listsUnfit(service, query.trim(), takes))
  const chosenAt = options.findIndex((option) => isPicked(option.service.name, option.model))
  const current = active === null ? chosenAt : options.findIndex((option) => option.id === active)
  const optionId = (index: number) => `${listId}-${index}`

  // The list opens at the model that is chosen, and the typing goes to the search, unless the editor already
  // asks for something else. On a touch screen the focus would raise the keyboard over the list.
  useEffect(() => {
    showIn(list.current, '[aria-selected="true"]')
    if (input.current?.form?.contains(document.activeElement)) return
    if (matchMedia('(pointer: fine)').matches) input.current?.focus({ preventScroll: true })
  }, [])

  const goTo = (index: number) => {
    const next = Math.max(0, Math.min(index, options.length - 1))
    setActive(options[next]?.id ?? null)
    showIn(list.current, `#${CSS.escape(optionId(next))}`)
  }
  const onKeyDown = (event: KeyboardEvent) => {
    if (!isUnmodifiedKeyDown(event)) return
    const chosen = options[current]
    switch (event.key) {
      case 'ArrowDown':
        event.preventDefault()
        return goTo(current + 1)
      case 'ArrowUp':
        event.preventDefault()
        return goTo(current - 1)
      case 'Enter':
        event.preventDefault()
        if (chosen) onPick(chosen.service.name, chosen.model)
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
          placeholder=${say('모델이나 서비스 이름', 'Model or service name')}
          autoComplete="off"
          spellCheck=${false}
          value=${query}
          onChange=${(event: SyntheticEvent<HTMLInputElement>) => {
            const next = event.currentTarget.value
            setQuery(next)
            setActive(groupsFor(stored.services, next, takes)[0]?.options[0]?.id ?? null)
          }}
          onKeyDown=${onKeyDown}
        />
      </label>
      <div
        ref=${list} id=${listId} className="mdl-options ap-scroll-shadow" role="listbox" aria-label=${say('모델', 'Models')}
        tabIndex=${-1}
        onMouseDown=${(event: MouseEvent) => event.preventDefault() /* The focus stays in the search, where the keys are read. */}
      >
        ${groups.map((group) => html`
          <div key=${group.id} role="group" aria-label=${group.head}>
            <div className="mdl-options-head" aria-hidden="true">${group.head}</div>
            ${group.options.map((option) => {
              index += 1
              const at = index
              const picked = isPicked(option.service.name, option.model)
              return html`
                <div
                  key=${option.id}
                  id=${optionId(at)}
                  role="option"
                  className="mdl-option"
                  aria-selected=${picked ? 'true' : 'false'}
                  data-active=${at === current ? 'true' : undefined}
                  onPointerMove=${() => { if (at !== current) setActive(option.id) }}
                  onClick=${() => {
                    setActive(option.id)
                    onPick(option.service.name, option.model)
                  }}
                >
                  <span className="mdl-option-name">${option.offer ? option.model : say(`${option.service.label} 서비스로`, `Through ${option.service.label}`)}</span>
                  <span className="mdl-option-side tnum">
                    ${picked && html`<${ShellIcon} name="check" size=${13} />`}
                    ${option.offer && (typeof option.offer.window === 'number' ? tokenWords(option.offer.window) : say('컨텍스트 모름', 'context unknown'))}
                  </span>
                </div>
              `
            })}
          </div>
        `)}
        ${unfit.map(({ name, label }) => html`
          <p key=${name} className="mdl-options-none">${say(`${label} 서비스의 이 모델은 이 일을 할 수 없습니다.`, `The one of ${label} cannot do this.`)}</p>
        `)}
        ${options.length === 0 && unfit.length === 0 && html`<p className="mdl-options-none">${say('맞는 모델이 없습니다.', 'No model matches.')}</p>`}
      </div>
    </div>
  `
}
