/**
 * The glyph of an Add-on's navigation category (`Lane_addon_category.t` on the server), or of the
 * Add-ons that declare none. One glyph per category, so the modules of a rack can be told apart by
 * kind before their titles are read.
 *
 * With `says` the glyph is an image that names the category. Without it the glyph is decoration
 * beside words that already name it, and is hidden from screen readers.
 */

import { AudioLines, Brain, ChartColumn, Globe, MessagesSquare, Puzzle, Terminal, type LucideIcon } from 'lucide-react'
import { html } from '../lib/html'
import { laneAddonCategoryLabel, type LaneAddonCategoryOrNone } from './lane-addon-menu'
import './lane-addon-category-glyph.css'

const GLYPHS: Readonly<Record<LaneAddonCategoryOrNone, LucideIcon>> = {
  memory_judgment: Brain,
  browser: Globe,
  external_communications: MessagesSquare,
  voice_media: AudioLines,
  execution_environment: Terminal,
  analysis: ChartColumn,
  uncategorized: Puzzle,
}

/** The glyph follows the size of the text it sits in. */
const GLYPH_SIZE = '1.1em'
const GLYPH_STROKE_WIDTH = 1.75

export interface LaneAddonCategoryGlyphProps {
  readonly category: LaneAddonCategoryOrNone
  /** True where no words beside the glyph name the category. */
  readonly says?: boolean
}

export function LaneAddonCategoryGlyph({ category, says = false }: LaneAddonCategoryGlyphProps) {
  const label = `분류: ${laneAddonCategoryLabel(category)}`
  return html`
    <span
      className="lane-addon-category-glyph"
      data-category-glyph=${category}
      role=${says ? 'img' : undefined}
      aria-label=${says ? label : undefined}
      aria-hidden=${says ? undefined : 'true'}
      title=${says ? label : undefined}
    >
      <${GLYPHS[category]} size=${GLYPH_SIZE} strokeWidth=${GLYPH_STROKE_WIDTH} aria-hidden="true" />
    </span>
  `
}
