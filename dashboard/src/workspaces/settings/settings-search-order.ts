/**
 * The web search services in the order a search tries them. The settings file holds them as one line of names; here
 * each is a row that says the key it needs and moves up, down or out. The services off the list wait under it.
 */

import { ArrowDown, ArrowUp, X } from 'lucide-react'
import { useLayoutEffect, useRef, type HTMLAttributes } from 'react'
import type { ConfigFieldSpec } from '../../api/config-schema'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import { secretIsSet } from './settings-change-preview'

export const SEARCH_ORDER_KEY = 'web_search.provider_order'

interface SearchService {
  readonly name: string
  readonly label: string
  /** The settings a call to it cannot do without: its key, then its address. */
  readonly needs: readonly string[]
  /** Other spellings the server reads as this service. */
  readonly aliases?: readonly string[]
  /** Searched only when the list names it: an empty list leaves it out. */
  readonly listedOnly?: true
  /** What it does that the name does not say. */
  readonly about?: string
}

/** The names `lib/config/web_search_provider.ml` reads. A name in the file that is not here stays as it is written. */
const SERVICES: readonly SearchService[] = [
  { name: 'searxng', label: 'SearXNG', needs: ['web_search.searxng_url'], aliases: ['searx'] },
  { name: 'brave', label: 'Brave', needs: ['BRAVE_SEARCH_API_KEY', 'web_search.brave_url'] },
  {
    name: 'brave_llm_context', label: 'Brave LLM Context', needs: ['BRAVE_SEARCH_API_KEY', 'web_search.brave_url'],
    aliases: ['brave-llm-context'], listedOnly: true, about: '페이지에서 질문에 맞는 부분을 뽑아 돌려줍니다. 키는 Brave와 같습니다.',
  },
  { name: 'tavily', label: 'Tavily', needs: ['TAVILY_API_KEY', 'web_search.tavily_url'] },
  { name: 'exa', label: 'Exa', needs: ['EXA_API_KEY', 'web_search.exa_url'] },
  { name: 'ollama', label: 'Ollama', needs: ['OLLAMA_API_KEY', 'web_search.ollama_url'] },
  { name: 'zai', label: 'Z.ai', needs: ['ZAI_API_KEY', 'web_search.zai_url'], aliases: ['z.ai'], listedOnly: true },
]

const serviceOf = (name: string) => SERVICES.find((service) => service.name === name)

/** The name the server reads a written one as, or the text itself when it names no service. */
function readName(written: string): string {
  const name = written.toLowerCase()
  return SERVICES.find((service) => service.name === name || service.aliases?.includes(name))?.name ?? written
}

export function searchOrderNames(text: string): readonly string[] {
  return [...new Set(text.split(',').map((name) => name.trim()).filter(Boolean).map(readName))]
}

/** The keys the rows of the services show, so the page draws no row of its own for them beside the order. */
const KEYS_ON_THE_ROWS: ReadonlySet<string> = new Set(SERVICES.flatMap(({ needs }) => needs).filter((key) => !key.startsWith('web_search.')))

export function besideSearchOrder(fields: readonly ConfigFieldSpec[]): readonly ConfigFieldSpec[] {
  return fields.some((field) => field.full_key === SEARCH_ORDER_KEY)
    ? fields.filter((field) => !KEYS_ON_THE_ROWS.has(field.full_key))
    : fields
}

/** The setting whose row shows a key of this section: a service's key stands in the row of the order. */
export function rowShowing(fullKey: string, fields: readonly ConfigFieldSpec[]): string {
  return besideSearchOrder(fields).some((field) => field.full_key === fullKey) ? fullKey : SEARCH_ORDER_KEY
}

type FieldOf = (fullKey: string) => ConfigFieldSpec | undefined

/** What a service still lacks, so every call to it fails, and the setting to type it in where one is on this page;
 *  null when nothing is known to be missing. */
function lackOf(name: string, fieldOf: FieldOf): { readonly word: string; readonly typedIn: string | null } | null {
  for (const needed of serviceOf(name)?.needs ?? []) {
    const field = fieldOf(needed)
    if (field === undefined) continue
    if (field.secret) {
      if (!secretIsSet(field.current_value)) return { word: '키 없음', typedIn: null }
    } else if (typeof field.current_value !== 'string' || field.current_value.trim() === '') return { word: '주소 없음', typedIn: needed }
  }
  return null
}

/** The variable that holds a service's key, and what to know about that key. */
function keyOf(name: string, fieldOf: FieldOf): { readonly variable: string; readonly note: string } | null {
  for (const needed of serviceOf(name)?.needs ?? []) {
    const field = fieldOf(needed)
    if (field?.secret) return { variable: field.env?.name ?? field.full_key, note: field.description }
  }
  return null
}

function ServiceWords({ name, fieldOf, onGoTo }: {
  readonly name: string
  readonly fieldOf: FieldOf
  readonly onGoTo: (fullKey: string) => void
}) {
  const lack = lackOf(name, fieldOf)
  const typedIn = lack?.typedIn ?? null
  const key = keyOf(name, fieldOf)
  const service = serviceOf(name)
  const label = service?.label ?? name
  const note = service?.about ?? key?.note
  return html`
    <div className="set-order-words">
      <span className="set-order-name">${label}</span>
      ${lack !== null
        ? html`<span className="set-order-lack">${lack.word}</span>`
        : key !== null && html`<span className="set-order-key">키 있음</span>`}
      ${typedIn !== null && html`
        <button type="button" className="btn-ghost btn-sm" aria-label=${`${label} 주소 넣기`} onClick=${() => onGoTo(typedIn)}>주소 넣기</button>
      `}
      ${key !== null && html`<code className="set-order-key">${key.variable}</code>`}
      ${note && html`<div className="set-field-desc"><${MarkdownContent} text=${note} /></div>`}
    </div>
  `
}

/** After a press the row is elsewhere: where it moves to, or the button that adds it back. */
type FocusTarget = { readonly name: string; readonly on: -1 | 1 | 'add' }

export function SearchOrder({ names, control, disabled, fieldOf, onGoTo, onOrder }: {
  readonly names: readonly string[]
  /** id, labels and descriptions the field gives its control. */
  readonly control: Pick<HTMLAttributes<HTMLElement>, 'id' | 'aria-labelledby' | 'aria-describedby'>
  readonly disabled: boolean
  readonly fieldOf: FieldOf
  /** Goes to the box that holds an address a service lacks. */
  readonly onGoTo: (fullKey: string) => void
  /** The new order; empty once the last service is taken out. */
  readonly onOrder: (names: readonly string[]) => void
}) {
  const root = useRef<HTMLDivElement>(null)
  const nextFocus = useRef<FocusTarget | null>(null)
  // A pressed button moves with its row or leaves with it, and the browser drops focus either way.
  useLayoutEffect(() => {
    const target = nextFocus.current
    if (target === null) return
    nextFocus.current = null
    const buttons = [...(root.current?.querySelectorAll<HTMLButtonElement>('button[data-step]') ?? [])]
      .filter((button) => button.dataset.name === target.name && !button.disabled)
    ;(buttons.find((button) => button.dataset.step === String(target.on)) ?? buttons[0] ?? root.current)?.focus()
  }, [names])

  const order = (next: readonly string[], focus: FocusTarget) => {
    nextFocus.current = focus
    onOrder(next)
  }
  const move = (index: number, on: -1 | 1) => {
    const moved = [...names]
    const [name] = moved.splice(index, 1)
    if (name === undefined) return
    moved.splice(index + on, 0, name)
    order(moved, { name, on })
  }
  const left = SERVICES.filter(({ name }) => !names.includes(name))
  const tried = names.length > 0 ? names : SERVICES.filter(({ listedOnly }) => !listedOnly).map(({ name }) => name)
  const cannotSearch = tried.every((name) => lackOf(name, fieldOf) !== null)
  const lackId = `${control.id}-lack`
  const leftId = `${control.id}-left`

  return html`
    <div className="set-order" ref=${root} role="group" tabIndex=${-1} ...${control}
      aria-describedby=${[control['aria-describedby'], cannotSearch && lackId].filter(Boolean).join(' ') || undefined}>
      ${cannotSearch && html`<p className="set-order-lack" id=${lackId} data-testid="search-order-none">${names.length > 0
        ? '이 순서로는 웹을 찾지 못합니다. 목록의 서비스마다 키나 주소가 빠져 있습니다.'
        : '목록이 비어 있으면 웹을 찾지 못합니다. 목록 없이 쓰는 서비스마다 키나 주소가 빠져 있습니다.'}</p>`}
      ${names.length === 0 && html`
        <p className="set-field-desc">목록이 비어 있으면 키나 주소가 있는 서비스를 모두 씁니다. ${SERVICES.filter(({ listedOnly }) => listedOnly).map(({ label }) => label).join('와 ')}는 목록에 더해야 씁니다.</p>
      `}
      ${names.length > 0 && html`
        <ol className="set-order-list" aria-labelledby=${control['aria-labelledby']}>
          ${names.map((name, index) => {
            const label = serviceOf(name)?.label ?? name
            return html`
              <li key=${name} className="set-order-item" data-service=${name}>
                <span className="mono tnum set-order-place" aria-hidden="true">${index + 1}</span>
                <${ServiceWords} name=${name} fieldOf=${fieldOf} onGoTo=${onGoTo} />
                <span className="set-order-buttons">
                  <button type="button" className="btn-ghost btn-sm" data-name=${name} data-step="-1" aria-label=${`${label} 위로`}
                    disabled=${disabled || index === 0} onClick=${() => move(index, -1)}>
                    <${ArrowUp} size=${14} aria-hidden="true" />
                  </button>
                  <button type="button" className="btn-ghost btn-sm" data-name=${name} data-step="1" aria-label=${`${label} 아래로`}
                    disabled=${disabled || index === names.length - 1} onClick=${() => move(index, 1)}>
                    <${ArrowDown} size=${14} aria-hidden="true" />
                  </button>
                  <button type="button" className="btn-ghost btn-sm" aria-label=${`${label} 빼기`} disabled=${disabled}
                    onClick=${() => order(names.filter((other) => other !== name), { name, on: 'add' })}>
                    <${X} size=${14} aria-hidden="true" />
                  </button>
                </span>
              </li>
            `
          })}
        </ol>
      `}
      ${left.length > 0 && html`
        <h4 id=${leftId} className="set-order-left">${names.length > 0 ? '쓰지 않는 서비스' : '서비스'}</h4>
        <ul className="set-order-list" aria-labelledby=${leftId}>
          ${left.map(({ name, label }) => html`
            <li key=${name} className="set-order-item" data-off=${name}>
              <${ServiceWords} name=${name} fieldOf=${fieldOf} onGoTo=${onGoTo} />
              <span className="set-order-buttons">
                <button type="button" className="btn-ghost btn-sm" data-name=${name} data-step="add" aria-label=${`${label} 더하기`}
                  disabled=${disabled} onClick=${() => order([...names, name], { name, on: -1 })}>
                  더하기
                </button>
              </span>
            </li>
          `)}
        </ul>
      `}
    </div>
  `
}
