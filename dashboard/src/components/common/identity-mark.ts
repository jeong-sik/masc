/**
 * The mark of one outside service a Keeper can attach to, or of one channel connector it is bound
 * through: its brand glyph, or the first letter of its label when `identity-glyphs.ts` has none for it.
 *
 * The mark is decoration beside a name or inside a labelled group, so it is hidden from screen readers.
 * It takes the text colour of where it sits and the size of `--identity-mark-size`.
 */

import { html } from '../../lib/html'
import { IDENTITY_GLYPH_PATHS, IDENTITY_GLYPH_VIEWBOX } from './identity-glyphs'
import './identity-mark.css'

export interface IdentityMarkProps {
  /** The id of `config/identity/<id>.toml`, or a channel connector's id. */
  readonly providerId: string
  readonly providerLabel: string
}

function monogram(label: string): string {
  return ([...label.trim()][0] ?? '').toUpperCase()
}

export function IdentityMark({ providerId, providerLabel }: IdentityMarkProps) {
  const glyph = IDENTITY_GLYPH_PATHS.get(providerId)
  return html`
    <span className="identity-mark" aria-hidden="true">
      ${glyph === undefined
        ? html`<span className="identity-mark-monogram">${monogram(providerLabel)}</span>`
        : html`<svg viewBox=${IDENTITY_GLYPH_VIEWBOX}><path d=${glyph} /></svg>`}
    </span>
  `
}
