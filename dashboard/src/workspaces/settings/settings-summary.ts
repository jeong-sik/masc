/**
 * The settings home: every page with what a person changes there, and under a
 * page the values this workspace changed on it. It edits nothing.
 */

import { Check, ChevronRight, Copy } from 'lucide-react'
import type { ConfigFieldSpec as ConfigField } from '../../api/config-schema'
import { html } from '../../lib/html'
import { changeValueText } from './settings-change-preview'
import { inGroups } from './settings-catalog'
import { EditedCount, openHere } from './settings-category-nav'
import { isChanged } from './settings-field-state'
import { useCopyConfigKey } from './use-copy-config-key'
import './settings-summary.css'

export interface HomePage {
  readonly id: string
  readonly title: string
  readonly about: string
  /** The heading it stands under. */
  readonly group: string | null
  /** The hash address of the page. */
  readonly href: string
  /** Fields with an edit not saved yet. */
  readonly edited?: number
  readonly fields: readonly ConfigField[]
}

interface SettingsHomeProps {
  readonly pages: readonly HomePage[]
  readonly onOpenPage: (id: string) => void
  readonly onOpenField: (pageId: string, fullKey: string) => void
  readonly showKeyPath?: boolean
}

/** What a changed value is set against: the value this build ships where
 *  the file writes another, else the default an environment value replaces. */
function valueBefore(field: ConfigField): unknown {
  switch (field.value_state) {
    case 'written_unlike_shipped':
      return field.shipped_value
    case 'optional_unset':
    case 'inherited':
    case 'written_as_shipped':
    case 'written_unshipped':
      return field.default_value
  }
}

/** Characters a long value keeps whole at its end: the file name of a
 *  credential path, the last segment of an id. */
const KEPT_TAIL = 16
const graphemes = new Intl.Segmenter(undefined, { granularity: 'grapheme' })
const isSpace = (grapheme: string | undefined) => grapheme !== undefined && /^\s+$/u.test(grapheme)

/** Split a value where its last {@link KEPT_TAIL} characters begin, counting
 *  what a reader sees as one character (an emoji, a decomposed Hangul
 *  syllable). The parts joined are the value as written. Each part is a box
 *  of its own and a box drops the spaces at its edges, so the cut steps back
 *  over a run of spaces before it: the head never ends in a space, and a tail
 *  that starts with one says so, for the space to be drawn as a gap. */
export function splitForTail(text: string): { readonly head: string; readonly tail: string; readonly tailAfterSpace: boolean } {
  const parts = Array.from(graphemes.segment(text), (part) => part.segment)
  let cut = Math.max(0, parts.length - KEPT_TAIL)
  while (cut > 0 && isSpace(parts[cut - 1])) cut -= 1
  return {
    head: parts.slice(0, cut).join(''),
    tail: parts.slice(cut).join(''),
    tailAfterSpace: cut > 0 && isSpace(parts[cut]),
  }
}

/** A value on one line that gives way in its middle, so two paths that differ
 *  only near the end still read apart. The head and tail together are the
 *  whole value, so a screen reader and a copy get all of it. */
export function ValueOnOneLine({ side, text, className }: {
  /** Which value it is, said in front of it. */
  readonly side: string
  readonly text: string
  readonly className: string
}) {
  const { head, tail, tailAfterSpace } = splitForTail(text)
  return html`
    <span className=${`mono set-change-value ${className}`} title=${text}>
      <span className="set-change-side">${`${side} `}</span>
      <span className="set-change-head">${head}</span>
      <span className=${tailAfterSpace ? 'set-change-tail set-change-tail--spaced' : 'set-change-tail'}>${tail}</span>
    </span>
  `
}

/** Short human entity/section name for dotted tables
 *  (e.g. `exec.ssh.endpoints.build` → `ssh · endpoints · build`)
 *  so summary cards remain distinguishable without exposing full TOML dot-paths. */
function summaryEntityLabel(field: ConfigField): string | null {
  const table = (field.table ?? '').trim()
  if (!table.includes('.')) return null
  const parts = table.split('.').slice(1).map((part) => part.trim()).filter(Boolean)
  return parts.length > 0 ? parts.join(' · ') : null
}

function ChangedValues({ page, onOpenField, showKeyPath, copiedKey, onCopyKey }: {
  readonly page: HomePage
  readonly onOpenField: SettingsHomeProps['onOpenField']
  readonly showKeyPath: boolean
  readonly copiedKey: string | null
  readonly onCopyKey: (fullKey: string) => void
}) {
  const fields = page.fields.filter(isChanged)
  if (fields.length === 0) return null
  return html`
    <ul className="set-change-cards" aria-label=${`${page.title} · 기본값과 다른 값`}>
      ${fields.map((field) => {
        const entity = summaryEntityLabel(field)
        return html`
        <li key=${field.full_key} className="set-change-card" data-change-key=${field.full_key}>
          <div className="set-change-card-head">
            <button type="button" className="set-change-name set-summary-open" title=${field.full_key}
              onClick=${() => onOpenField(page.id, field.full_key)}>
              <strong>${field.label || field.key}</strong>
              ${showKeyPath
                ? html`<span className="mono set-change-key">${field.full_key}</span>`
                : entity !== null && html`<span className="set-change-category">${entity}</span>`}
            </button>
            <div className="set-change-card-actions">
              ${field.provenance === 'env_override'
                ? html`<span className="set-pill set-pill--env">환경변수</span>`
                : html`<span className="set-pill set-pill--changed">기본값과 다름</span>`}
              ${showKeyPath && html`<button
                type="button"
                className="btn-ghost btn-sm set-copy-key-btn"
                title=${`${field.full_key} 복사`}
                aria-label=${`${field.full_key} 키 경로 복사`}
                onClick=${() => onCopyKey(field.full_key)}
              >
                ${copiedKey === field.full_key
                  ? html`<${Check} size=${12} aria-hidden="true" />`
                  : html`<${Copy} size=${12} aria-hidden="true" />`}
              </button>`}
            </div>
          </div>
          <div className="set-change-values">
            <${ValueOnOneLine} side="지금" text=${changeValueText(field, field.current_value)} className="set-change-after" />
            <${ValueOnOneLine} side="기본값" text=${changeValueText(field, valueBefore(field))} className="set-change-before" />
          </div>
        </li>
      `
      })}
    </ul>
  `
}

export function SettingsHome({ pages, onOpenPage, onOpenField, showKeyPath = false }: SettingsHomeProps) {
  const { copiedKey, copyConfigKey } = useCopyConfigKey()
  return html`
    <div className="set-home" data-testid="settings-home">
      ${inGroups(pages).map(({ title, items }) => html`
        <section key=${title ?? items[0]!.id} className="set-home-part">
          ${title !== null && html`<h3>${title}</h3>`}
          <ul>
            ${items.map((page) => html`
              <li key=${page.id} className="set-home-page" data-page=${page.id}>
                <a className="set-home-open" href=${page.href} onClick=${openHere(() => onOpenPage(page.id))}>
                  <strong>${page.title}<${EditedCount} edited=${page.edited} /></strong>
                  <span>${page.about}</span>
                  <${ChevronRight} size=${14} aria-hidden="true" />
                </a>
                <${ChangedValues} page=${page} onOpenField=${onOpenField} showKeyPath=${showKeyPath}
                  copiedKey=${copiedKey} onCopyKey=${(fullKey: string) => void copyConfigKey(fullKey)} />
              </li>
            `)}
          </ul>
        </section>
      `)}
    </div>
  `
}
