/**
 * The glyph of an Add-on's navigation category (`Lane_addon_category.t` on the server), or of the
 * Add-ons that declare none. One glyph per category, so the modules of a rack can be told apart by
 * kind before their titles are read.
 *
 * With `says` the glyph is an image named by its `title`, which is also what pointing at it shows.
 * Without it the glyph is decoration beside words that already name the category, and is hidden from
 * screen readers.
 *
 * `LaneAddonCategoryTitled` is a title led by the glyph: the glyph stays on the title's first line
 * however the title wraps.
 */

import type { ReactNode } from 'react'
import { html } from '../lib/html'
import { LANE_ADDON_CATEGORY_GLYPH_PATHS, LANE_ADDON_CATEGORY_GLYPH_VIEWBOX } from './lane-addon-category-glyph-paths'
import { laneAddonCategoryLabel, type LaneAddonCategoryOrNone } from './lane-addon-menu'
import './lane-addon-category-glyph.css'

export interface LaneAddonCategoryGlyphProps {
  readonly category: LaneAddonCategoryOrNone
  /** True where no words beside the glyph name the category. */
  readonly says?: boolean
}

export function LaneAddonCategoryGlyph({ category, says = false }: LaneAddonCategoryGlyphProps) {
  return html`
    <span
      className="lane-addon-category-glyph"
      data-category-glyph=${category}
      role=${says ? 'img' : undefined}
      title=${says ? `분류: ${laneAddonCategoryLabel(category)}` : undefined}
      aria-hidden=${says ? undefined : 'true'}
    >
      <svg viewBox=${LANE_ADDON_CATEGORY_GLYPH_VIEWBOX} aria-hidden="true">
        <path d=${LANE_ADDON_CATEGORY_GLYPH_PATHS[category]} />
      </svg>
    </span>
  `
}

export interface LaneAddonCategoryTitledProps extends LaneAddonCategoryGlyphProps {
  readonly children: ReactNode
}

export function LaneAddonCategoryTitled({ category, says = false, children }: LaneAddonCategoryTitledProps) {
  return html`
    <span className="lane-addon-category-titled">
      <${LaneAddonCategoryGlyph} category=${category} says=${says} />
      <span className="lane-addon-category-titled-text">${children}</span>
    </span>
  `
}
