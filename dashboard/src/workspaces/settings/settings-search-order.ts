/**
 * The web search services in the order a search tries them. The settings file holds them as one line of names; here
 * each is a row that moves up, down or out, and one box adds another.
 */

import { ArrowDown, ArrowUp, X } from 'lucide-react'
import { useLayoutEffect, useRef, type HTMLAttributes, type SyntheticEvent } from 'react'
import type { ConfigFieldSpec } from '../../api/config-schema'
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
}

/** The names `lib/config/web_search_provider.ml` reads. A name in the file that is not here stays as it is written. */
const SERVICES: readonly SearchService[] = [
  { name: 'searxng', label: 'SearXNG', needs: ['web_search.searxng_url'], aliases: ['searx'] },
  { name: 'brave', label: 'Brave', needs: ['BRAVE_SEARCH_API_KEY', 'web_search.brave_url'] },
  {
    name: 'brave_llm_context', label: 'Brave LLM Context', needs: ['BRAVE_SEARCH_API_KEY', 'web_search.brave_url'],
    aliases: ['brave-llm-context'], listedOnly: true,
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

/** What a listed service still lacks, so every call to it fails; null when nothing is known to be missing. */
function lackOf(name: string, fieldOf: (fullKey: string) => ConfigFieldSpec | undefined): string | null {
  for (const needed of serviceOf(name)?.needs ?? []) {
    const field = fieldOf(needed)
    if (field === undefined) continue
    if (field.secret) {
      if (!secretIsSet(field.current_value)) return 'API 키 없음'
    } else if (typeof field.current_value !== 'string' || field.current_value.trim() === '') return '주소 없음'
  }
  return null
}

type FocusTarget = { readonly name: string; readonly step: -1 | 1 } | 'add'

export function SearchOrder({ names, control, disabled, fieldOf, onOrder }: {
  readonly names: readonly string[]
  /** id, labels and descriptions the field gives its control. */
  readonly control: Pick<HTMLAttributes<HTMLElement>, 'id' | 'aria-labelledby' | 'aria-describedby' | 'aria-invalid'>
  readonly disabled: boolean
  readonly fieldOf: (fullKey: string) => ConfigFieldSpec | undefined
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
    if (target === 'add') {
      root.current?.querySelector('select')?.focus()
      return
    }
    const buttons = [...(root.current?.querySelectorAll<HTMLButtonElement>('button[data-step]') ?? [])]
      .filter((button) => button.dataset.name === target.name && !button.disabled)
    ;(buttons.find((button) => button.dataset.step === String(target.step)) ?? buttons[0])?.focus()
  }, [names])

  const move = (index: number, step: -1 | 1) => {
    const moved = [...names]
    const [name] = moved.splice(index, 1)
    if (name === undefined) return
    moved.splice(index + step, 0, name)
    nextFocus.current = { name, step }
    onOrder(moved)
  }
  const left = SERVICES.filter(({ name }) => !names.includes(name))
  const tried = names.length > 0 ? names : SERVICES.filter(({ listedOnly }) => !listedOnly).map(({ name }) => name)
  const cannotSearch = tried.every((name) => lackOf(name, fieldOf) !== null)
  const lackId = `${control.id}-lack`

  return html`
    <div className="set-order" ref=${root}>
      ${cannotSearch && html`<p className="set-order-lack" id=${lackId} data-testid="search-order-none">이 순서로는 웹을 찾을 수 없습니다. 아래 「키와 주소」에서 이 목록에 있는 서비스의 키나 주소를 넣으세요. 다른 서비스는 목록에 먼저 더해야 합니다.</p>`}
      ${names.length === 0 && !cannotSearch && html`
        <p className="set-field-desc">목록이 비어 있어 키나 주소가 있는 서비스를 모두 씁니다. ${SERVICES.filter(({ listedOnly }) => listedOnly).map(({ label }) => label).join('와 ')}는 목록에 더해야 씁니다.</p>
      `}
      ${names.length > 0 && html`
        <ol className="set-order-list" aria-labelledby=${control['aria-labelledby']}>
          ${names.map((name, index) => {
            const label = serviceOf(name)?.label ?? name
            const lack = lackOf(name, fieldOf)
            return html`
              <li key=${name} className="set-order-item" data-service=${name}>
                <span className="mono tnum set-order-place" aria-hidden="true">${index + 1}</span>
                <span className="set-order-name">${label}</span>
                ${lack !== null && html`<span className="set-order-lack">${lack}</span>`}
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
                    onClick=${() => {
                      nextFocus.current = 'add'
                      onOrder(names.filter((other) => other !== name))
                    }}>
                    <${X} size=${14} aria-hidden="true" />
                  </button>
                </span>
              </li>
            `
          })}
        </ol>
      `}
      <select className="ap-select" ...${control}
        aria-describedby=${[control['aria-describedby'], cannotSearch && lackId].filter(Boolean).join(' ') || undefined}
        disabled=${disabled || left.length === 0} value=""
        onChange=${(e: SyntheticEvent) => {
          const { value } = e.currentTarget as HTMLSelectElement
          if (value === '') return
          // The box closes once every service is listed, so the row just added takes the focus.
          if (left.length === 1) nextFocus.current = { name: value, step: -1 }
          onOrder([...names, value])
        }}>
        <option value="">${left.length === 0 ? '더할 서비스가 없습니다' : '서비스 더하기'}</option>
        ${left.map(({ name, label }) => {
          const lack = lackOf(name, fieldOf)
          return html`<option key=${name} value=${name}>${lack === null ? label : `${label} · ${lack}`}</option>`
        })}
      </select>
    </div>
  `
}
