/**
 * The mark of one outside service a Keeper can attach to, or of one channel connector it is bound
 * through: its brand glyph, or the first letter of its label when `identity-glyphs.ts` has none for it.
 *
 * The mark is decoration beside a name or inside a labelled group, so it is hidden from screen readers.
 * It takes the text colour of where it sits, or its own with `brand`, and the size of `--identity-mark-size`.
 */

import { html } from '../../lib/html'
import { IDENTITY_GLYPH_PATHS, IDENTITY_GLYPH_VIEWBOX } from './identity-glyphs'
import './identity-brands.css'
import './identity-mark.css'

export interface IdentityMarkProps {
  /** The id of `config/identity/<id>.toml`, or a channel connector's id. */
  readonly providerId: string
  readonly providerLabel: string
  /** The service's own colour: on a tile of it, for a list where the marks tell the rows apart, or as softened
      ink, for small marks in a row that says other things too. */
  readonly brand?: 'tile' | 'ink'
}

function monogram(label: string): string {
  return ([...label.trim()][0] ?? '').toUpperCase()
}

export function IdentityMark({ providerId, providerLabel, brand }: IdentityMarkProps) {
  const glyph = IDENTITY_GLYPH_PATHS.get(providerId)
  return html`
    <span className=${brand ? `identity-mark identity-mark-${brand}` : 'identity-mark'} data-provider=${brand && providerId}
      aria-hidden="true">
      ${glyph === undefined
        ? html`<span className="identity-mark-monogram">${monogram(providerLabel)}</span>`
        : html`<svg viewBox=${IDENTITY_GLYPH_VIEWBOX}><path d=${glyph} /></svg>`}
    </span>
  `
}
