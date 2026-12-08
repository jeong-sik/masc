/**
 * Tactile seed-based Dieter Rams / Swiss Bauhaus isometric SVG poster synthesizer.
 *
 * Replaces sparse 2D wireframe placeholders with rich, shaded, multi-layered
 * miniature matted industrial prints (`120×90` for wide `4:3` tiles, `90×90`
 * for square/slim tiles — crisp from `84×60` down to `28×28`).
 *
 * - 8 curated matte studio palettes (warm ivory, brushed aluminum, warm stone,
 *   mineral off-white, gallery cream, cool slate, linen, chalk).
 * - 12 distinct shaded architectural compositions with 3-face isometric shading
 *   (lit top, mid left, dark right) and soft contact shadows.
 * - Deterministic seed-driven variation (`hashLaneSeed`) with React `useId()`
 *   scoped `<defs>` gradient IDs so sibling tiles never collide in the DOM.
 * - Zero JSX (React 19 + `htm`).
 */

import { html } from '../../lib/html'
import { useId } from 'react'
import { hashLaneSeed, type BuiltInCoverSlug } from './lane-identity'

export interface BauhausPosterPalette {
  readonly id: string
  readonly bgTop: string
  readonly bgBot: string
  readonly floor: string
  readonly frame: string
  readonly inkTop: string
  readonly inkLeft: string
  readonly inkRight: string
  readonly accentA: string
  readonly accentALit: string
  readonly accentADark: string
  readonly accentB: string
  readonly accentBLit: string
  readonly accentBDark: string
  readonly paper: string
  readonly shadow: string
}

export const BAUHAUS_POSTER_PALETTES: readonly BauhausPosterPalette[] = [
  {
    id: 'ivory-braun',
    bgTop: '#f5f1e9',
    bgBot: '#e8e1d4',
    floor: '#dfd7c7',
    frame: '#cfc6b4',
    inkTop: '#464b55',
    inkLeft: '#2c3038',
    inkRight: '#1c1f25',
    accentA: '#e85a2a',
    accentALit: '#f77d52',
    accentADark: '#b03d17',
    accentB: '#c99738',
    accentBLit: '#e2b75c',
    accentBDark: '#926a1c',
    paper: '#fbf9f4',
    shadow: '#9f9686',
  },
  {
    id: 'aluminum-cobalt',
    bgTop: '#edf0f3',
    bgBot: '#dce1e7',
    floor: '#cfd6de',
    frame: '#bcc5cf',
    inkTop: '#434a57',
    inkLeft: '#2a2f39',
    inkRight: '#1b1f26',
    accentA: '#2f6fe4',
    accentALit: '#5991f5',
    accentADark: '#1e4ea8',
    accentB: '#e44e26',
    accentBLit: '#f4724e',
    accentBDark: '#a83415',
    paper: '#f7f9fb',
    shadow: '#8f9aa8',
  },
  {
    id: 'stone-brass',
    bgTop: '#efebe2',
    bgBot: '#e1dacc',
    floor: '#d6cebe',
    frame: '#c4baaa',
    inkTop: '#494d54',
    inkLeft: '#2f3238',
    inkRight: '#1f2126',
    accentA: '#c89b3c',
    accentALit: '#e0b960',
    accentADark: '#8e6b21',
    accentB: '#c9593b',
    accentBLit: '#df7b5f',
    accentBDark: '#913b24',
    paper: '#f9f6f0',
    shadow: '#9a9080',
  },
  {
    id: 'mineral-emerald',
    bgTop: '#eef3ef',
    bgBot: '#dce6df',
    floor: '#cedbd2',
    frame: '#b8c8be',
    inkTop: '#354840',
    inkLeft: '#21302a',
    inkRight: '#15201c',
    accentA: '#1f9d66',
    accentALit: '#3fc086',
    accentADark: '#136e46',
    accentB: '#d9931e',
    accentBLit: '#efb347',
    accentBDark: '#9e680e',
    paper: '#f8fbf9',
    shadow: '#899c90',
  },
  {
    id: 'cream-ultramarine',
    bgTop: '#f6f1e6',
    bgBot: '#e9e0cd',
    floor: '#dfd4bd',
    frame: '#ccc0a6',
    inkTop: '#3a3f4d',
    inkLeft: '#222631',
    inkRight: '#151821',
    accentA: '#2c49c9',
    accentALit: '#5470e4',
    accentADark: '#1c3191',
    accentB: '#e09b1c',
    accentBLit: '#f3b948',
    accentBDark: '#a36d0d',
    paper: '#fcf9f2',
    shadow: '#9e927c',
  },
  {
    id: 'slate-coral',
    bgTop: '#e9edf4',
    bgBot: '#d7dfeb',
    floor: '#cbd4e2',
    frame: '#b6c1d3',
    inkTop: '#3e4554',
    inkLeft: '#262b36',
    inkRight: '#181c24',
    accentA: '#e8634a',
    accentALit: '#f6856f',
    accentADark: '#af412d',
    accentB: '#c99a3a',
    accentBLit: '#e1b95f',
    accentBDark: '#906b20',
    paper: '#f6f8fc',
    shadow: '#8893a6',
  },
  {
    id: 'linen-walnut',
    bgTop: '#f4ede3',
    bgBot: '#e6dac8',
    floor: '#dcccb7',
    frame: '#c9b69f',
    inkTop: '#5c473b',
    inkLeft: '#3e2f27',
    inkRight: '#291e18',
    accentA: '#dc8d1c',
    accentALit: '#f0ab44',
    accentADark: '#9f620d',
    accentB: '#d94927',
    accentBLit: '#ef6e4e',
    accentBDark: '#9c3017',
    paper: '#fbf7f1',
    shadow: '#9c8b78',
  },
  {
    id: 'chalk-teal',
    bgTop: '#f0f2f1',
    bgBot: '#e0e4e2',
    floor: '#d2d8d5',
    frame: '#bec6c2',
    inkTop: '#383e45',
    inkLeft: '#22262b',
    inkRight: '#14171a',
    accentA: '#1b8f8c',
    accentALit: '#3bb2af',
    accentADark: '#106260',
    accentB: '#c96a3b',
    accentBLit: '#e18b60',
    accentBDark: '#8e4623',
    paper: '#f9fbfa',
    shadow: '#8d9692',
  },
] as const

export interface PosterVariationSpec {
  readonly paletteIndex: number
  readonly flipX: boolean
  readonly swapAccent: boolean
  readonly liftScale: number
  readonly offsetX: number
  readonly offsetY: number
  readonly counterweightMode: 0 | 1 | 2
}

/** Pure deterministic variation parameters derived from `(theme, seed)`. */
export function computePosterVariation(theme: BuiltInCoverSlug, seed: string): PosterVariationSpec {
  const h1 = hashLaneSeed(`${theme}::${seed}`)
  const h2 = hashLaneSeed(`${seed}::${theme}::v7`)
  const cw = (h2 >>> 14) % 3
  return {
    paletteIndex: h1 % BAUHAUS_POSTER_PALETTES.length,
    flipX: ((h1 >>> 4) & 1) === 1,
    swapAccent: ((h1 >>> 7) & 1) === 1,
    liftScale: 0.86 + ((h2 % 29) / 100), // 0.86..1.14
    offsetX: ((h2 >>> 6) % 7) - 3, // -3..+3
    offsetY: ((h2 >>> 10) % 5) - 2, // -2..+2
    counterweightMode: cw === 0 ? 0 : cw === 1 ? 1 : 2,
  }
}

function f(n: number): string {
  return n.toFixed(1)
}

function polyStr(pts: readonly (readonly [number, number])[]): string {
  return pts.map(([x, y]) => `${f(x)},${f(y)}`).join(' ')
}

/** Renders a crisp 3-face isometric prism (lit top, mid left, dark right). */
function isoBox(
  cx: number,
  cy: number,
  sx: number,
  sy: number,
  h: number,
  cTop: string,
  cLeft: string,
  cRight: string,
) {
  const dx1 = sx * 0.866
  const dy1 = sx * 0.48
  const dx2 = -sy * 0.866
  const dy2 = sy * 0.48
  const top: readonly (readonly [number, number])[] = [
    [cx, cy - h],
    [cx + dx1, cy + dy1 - h],
    [cx + dx1 + dx2, cy + dy1 + dy2 - h],
    [cx + dx2, cy + dy2 - h],
  ]
  const left: readonly (readonly [number, number])[] = [
    [cx + dx2, cy + dy2 - h],
    [cx + dx1 + dx2, cy + dy1 + dy2 - h],
    [cx + dx1 + dx2, cy + dy1 + dy2],
    [cx + dx2, cy + dy2],
  ]
  const right: readonly (readonly [number, number])[] = [
    [cx + dx1, cy + dy1 - h],
    [cx + dx1 + dx2, cy + dy1 + dy2 - h],
    [cx + dx1 + dx2, cy + dy1 + dy2],
    [cx + dx1, cy + dy1],
  ]
  return html`
    <g>
      <polygon points=${polyStr(left)} fill=${cLeft} />
      <polygon points=${polyStr(right)} fill=${cRight} />
      <polygon points=${polyStr(top)} fill=${cTop} />
    </g>
  `
}

interface PaletteColors {
  readonly p: BauhausPosterPalette
  readonly a: string
  readonly aLit: string
  readonly aDark: string
  readonly b: string
  readonly bLit: string
  readonly bDark: string
}

function renderComposition(
  theme: BuiltInCoverSlug,
  c: PaletteColors,
  lift: number,
  shadowId: string,
) {
  const { p, a, aLit, aDark, b, bLit, bDark } = c
  const contact = (cx: number, cy: number, rx: number, ry: number) => html`
    <ellipse cx=${f(cx)} cy=${f(cy)} rx=${f(rx)} ry=${f(ry)} fill=${`url(#${shadowId})`} />
  `

  switch (theme) {
    case 'it-studio':
      // 1. Modular conduit blocks linked by precision bus bridge
      return html`
        <g>
          ${contact(45, 67, 30, 10)}
          ${isoBox(31, 56, 14, 14, 16 * lift, p.inkTop, p.inkLeft, p.inkRight)}
          ${isoBox(58, 55, 13, 13, 21 * lift, aLit, a, aDark)}
          ${isoBox(45, 63, 15, 11, 10, p.paper, '#dad4c8', '#bfb8aa')}
          <polygon points=${`31,${f(56 - 16 * lift + 2)} 58,${f(55 - 21 * lift + 4)} 58,${f(55 - 21 * lift + 9)} 31,${f(56 - 16 * lift + 7)}`} fill=${b} opacity="0.92" />
          <circle cx="31" cy=${f(56 - 16 * lift + 6)} r="3.4" fill=${p.paper} />
          <circle cx="31" cy=${f(56 - 16 * lift + 6)} r="1.7" fill=${a} />
          ${isoBox(45, 43, 9, 9, 10 * lift, bLit, b, bDark)}
        </g>
      `

    case 'publishing-house':
      // 2. Layered folded folio + bookmark ribbon + proof disc
      return html`
        <g>
          ${contact(45, 69, 29, 9)}
          ${isoBox(45, 64, 24, 18, 7, '#d6cfc2', p.inkLeft, p.inkRight)}
          <polygon points="18,45 45,33 45,59 18,65" fill=${p.paper} />
          <polygon points="45,33 72,45 72,65 45,59" fill="#eae3d5" />
          <line x1="45" y1="33" x2="45" y2="59" stroke=${p.inkRight} strokeWidth="1.6" />
          <polygon points="56,37 63,40 63,56 59.5,52 56,55" fill=${a} />
          <rect x="24" y="45" width="14" height="3.2" rx="1.4" transform="skewY(-14)" fill=${p.inkLeft} opacity="0.8" />
          <rect x="24" y="51" width="11" height="2.4" rx="1.2" transform="skewY(-14)" fill=${p.inkTop} opacity="0.55" />
          <circle cx="62" cy="58" r="6" fill=${b} />
          <circle cx="62" cy="58" r="2.2" fill=${p.paper} />
        </g>
      `

    case 'music-studio':
      // 3. Twin precision tape reels + shaded harmonic wave bars
      return html`
        <g>
          ${contact(45, 69, 31, 8)}
          <rect x="14" y="23" width="62" height="40" rx="6" fill=${p.inkLeft} />
          <rect x="14" y="21" width="62" height="36" rx="6" fill=${p.inkTop} />
          <circle cx="32" cy="39" r="12" fill=${a} />
          <circle cx="32" cy="39" r="5" fill=${p.paper} />
          <circle cx="32" cy="39" r="2" fill=${p.inkRight} />
          <circle cx="58" cy="39" r="12" fill=${b} />
          <circle cx="58" cy="39" r="5" fill=${p.paper} />
          <circle cx="58" cy="39" r="2" fill=${p.inkRight} />
          <rect x="22" y="59" width="4.5" height=${f(10 * lift)} rx="2" fill=${a} transform=${`translate(0, ${f(-6 * lift)})`} />
          <rect x="30" y="59" width="4.5" height=${f(15 * lift)} rx="2" fill=${p.paper} transform=${`translate(0, ${f(-11 * lift)})`} />
          <rect x="38" y="59" width="4.5" height=${f(12 * lift)} rx="2" fill=${b} transform=${`translate(0, ${f(-8 * lift)})`} />
          <rect x="46" y="59" width="4.5" height=${f(16 * lift)} rx="2" fill=${aLit} transform=${`translate(0, ${f(-12 * lift)})`} />
          <rect x="54" y="59" width="4.5" height=${f(11 * lift)} rx="2" fill=${p.paper} transform=${`translate(0, ${f(-7 * lift)})`} />
          <rect x="62" y="59" width="4.5" height=${f(8 * lift)} rx="2" fill=${bLit} transform=${`translate(0, ${f(-4 * lift)})`} />
        </g>
      `

    case 'goal-campaign':
      // 4. Rising stepped terrace monolith + summit beacon flag
      return html`
        <g>
          ${contact(45, 70, 30, 9)}
          ${isoBox(31, 63, 14, 14, 14 * lift, p.inkTop, p.inkLeft, p.inkRight)}
          ${isoBox(44, 57, 14, 14, 24 * lift, bLit, b, bDark)}
          ${isoBox(56, 51, 14, 14, 34 * lift, p.paper, '#dad3c4', '#b8b0a0')}
          <rect x="55" y=${f(51 - 34 * lift - 14)} width="2.4" height="15" rx="1" fill=${p.inkRight} />
          <polygon points=${`57,${f(51 - 34 * lift - 14)} 72,${f(51 - 34 * lift - 9)} 57,${f(51 - 34 * lift - 4)}`} fill=${a} />
          <circle cx="56" cy=${f(51 - 34 * lift - 14)} r="2.2" fill=${aLit} />
        </g>
      `

    case 'security-vault':
      // 5. Cylindrical vault dial + brass ring + latch bar
      return html`
        <g>
          ${contact(45, 69, 27, 9)}
          ${isoBox(45, 61, 22, 22, 22 * lift, p.inkTop, p.inkLeft, p.inkRight)}
          <circle cx="45" cy="43" r="15.5" fill=${bDark} />
          <circle cx="45" cy="41.5" r="14.5" fill=${b} />
          <circle cx="45" cy="41.5" r="9.5" fill=${p.inkLeft} />
          <circle cx="45" cy="41.5" r="4.5" fill=${a} />
          <rect x="56" y="38.5" width="14" height="6" rx="3" fill=${p.paper} />
          <rect x="44" y="29" width="2" height="4" rx="1" fill=${p.paper} />
          <rect x="44" y="50" width="2" height="4" rx="1" fill=${p.paper} />
        </g>
      `

    case 'radar-telemetry':
      // 6. Parabolic radar dish + shaded concentric arcs + live pip
      return html`
        <g>
          ${contact(45, 69, 28, 9)}
          <path d="M 19 52 A 27 27 0 0 1 71 52" fill="none" stroke=${p.frame} strokeWidth="4.2" strokeLinecap="round" />
          <path d="M 25 52 A 20 20 0 0 1 65 52" fill="none" stroke=${a} strokeWidth="3.8" strokeLinecap="round" opacity="0.88" />
          <path d="M 32 52 A 13 13 0 0 1 58 52" fill="none" stroke=${b} strokeWidth="3.6" strokeLinecap="round" />
          ${isoBox(45, 63, 15, 13, 10, p.inkTop, p.inkLeft, p.inkRight)}
          <line x1="45" y1="53" x2="60" y2=${f(31 / lift)} stroke=${p.inkRight} strokeWidth="3.4" strokeLinecap="round" />
          <circle cx="45" cy="53" r="4.8" fill=${p.inkLeft} />
          <circle cx="45" cy="53" r="2" fill=${p.paper} />
          <circle cx="60" cy=${f(31 / lift)} r="4" fill=${b} />
        </g>
      `

    case 'data-prism':
      // 7. Terraced isometric bar chart + faceted dark prism
      return html`
        <g>
          ${contact(45, 69, 30, 9)}
          ${isoBox(25, 62, 10, 10, 15 * lift, aLit, a, aDark)}
          ${isoBox(38, 60, 10, 10, 26 * lift, bLit, b, bDark)}
          ${isoBox(51, 58, 10, 10, 35 * lift, aLit, a, aDark)}
          <polygon points="57,62 67,29 76,60" fill=${p.inkLeft} />
          <polygon points="67,29 76,60 66,66" fill=${p.inkRight} />
          <polygon points="67,29 57,62 66,66" fill=${p.inkTop} />
        </g>
      `

    case 'design-atelier':
      // 8. Bauhaus drafting circle, triangle & weighted L-square
      return html`
        <g>
          ${contact(45, 70, 29, 8)}
          <circle cx="34" cy="40" r="18" fill=${a} />
          <polygon points="39,61 57,22 75,61" fill=${b} />
          <path d="M 20 55 L 72 55 L 72 64 L 20 64 Z" fill=${p.inkLeft} />
          <path d="M 20 53 L 72 53 L 72 57 L 20 57 Z" fill=${p.inkTop} />
          <circle cx="49" cy="44" r="7.5" fill=${p.paper} />
          <circle cx="49" cy="44" r="3.4" fill=${p.inkRight} />
        </g>
      `

    case 'incident-rescue':
      // 9. Tactile circuit-breaker toggle block + pulse bridge
      return html`
        <g>
          ${contact(45, 69, 29, 9)}
          ${isoBox(45, 63, 24, 17, 13, p.inkTop, p.inkLeft, p.inkRight)}
          ${isoBox(37, 51, 11, 10, 19 * lift, aLit, a, aDark)}
          <rect x="50" y="38" width="21" height="10" rx="5" fill=${bDark} />
          <rect x="50" y="36.5" width="21" height="9" rx="4.5" fill=${b} />
          <circle cx="65.5" cy="41" r="3.6" fill=${p.paper} />
          <circle cx="31" cy="59" r="2.2" fill=${aLit} />
        </g>
      `

    case 'knowledge-archive':
      // 10. Stepped card-catalog drawers + brass index tabs
      return html`
        <g>
          ${contact(45, 70, 28, 9)}
          ${isoBox(47, 64, 21, 15, 11, p.inkTop, p.inkLeft, p.inkRight)}
          ${isoBox(45, 52, 21, 15, 11, '#d8d1c4', p.inkTop, p.inkLeft)}
          ${isoBox(43, 40, 21, 15, 11 * lift, bLit, b, bDark)}
          <rect x="36" y=${f(40 - 11 * lift - 4)} width="14" height="5" rx="2" fill=${a} />
          <rect x="33" y="55" width="8" height="2.4" rx="1.2" transform="skewY(26)" fill=${p.paper} opacity="0.85" />
          <rect x="35" y="43" width="8" height="2.4" rx="1.2" transform="skewY(26)" fill=${p.paper} opacity="0.9" />
        </g>
      `

    case 'schedule-chronos':
      // 11. Minimalist split flip-clock + planetary dial hands
      return html`
        <g>
          ${contact(45, 69, 30, 8)}
          <rect x="17" y="25" width="25" height="36" rx="5" fill=${p.inkRight} />
          <rect x="17" y="23" width="25" height="35" rx="5" fill=${p.inkLeft} />
          <rect x="48" y="25" width="25" height="36" rx="5" fill=${p.inkRight} />
          <rect x="48" y="23" width="25" height="35" rx="5" fill=${p.inkLeft} />
          <line x1="17" y1="40.5" x2="73" y2="40.5" stroke=${p.bgTop} strokeWidth="1.8" />
          <circle cx="29.5" cy="40.5" r="8.5" fill="none" stroke=${p.paper} strokeWidth="3.4" />
          <circle cx="60.5" cy="40.5" r="9" fill=${a} />
          <line x1="60.5" y1="40.5" x2="60.5" y2="33.5" stroke=${p.paper} strokeWidth="2.4" strokeLinecap="round" />
          <line x1="60.5" y1="40.5" x2="66" y2="43.5" stroke=${bLit} strokeWidth="2.2" strokeLinecap="round" />
        </g>
      `

    case 'solo-workbench':
      // 12. Cantilevered desk lamp + lit isometric craft block
      return html`
        <g>
          ${contact(45, 70, 29, 9)}
          ${isoBox(45, 65, 24, 17, 10, '#dfd4c1', '#c1b299', '#998b74')}
          ${isoBox(37, 54, 11, 11, 12 * lift, aLit, a, aDark)}
          <path d="M 60 54 L 60 26 L 41 26" fill="none" stroke=${p.inkLeft} strokeWidth="3.6" strokeLinecap="round" strokeLinejoin="round" />
          <path d="M 31 32 A 10 10 0 0 1 51 32 Z" fill=${b} />
          <ellipse cx="41" cy="33" rx="3.4" ry="1.8" fill=${p.paper} />
          <polygon points="34,33 48,33 45,45 31,45" fill=${bLit} opacity="0.16" />
        </g>
      `
  }
}

export interface LaneGenerativePosterProps {
  readonly theme: BuiltInCoverSlug
  readonly seed: string
  readonly wide: boolean
}

export function LaneGenerativePoster(props: LaneGenerativePosterProps) {
  const reactId = useId().replace(/[^a-zA-Z0-9_-]/g, '')
  const spec = computePosterVariation(props.theme, props.seed)
  const palette = BAUHAUS_POSTER_PALETTES[spec.paletteIndex]!
  const colors: PaletteColors = spec.swapAccent
    ? {
        p: palette,
        a: palette.accentB,
        aLit: palette.accentBLit,
        aDark: palette.accentBDark,
        b: palette.accentA,
        bLit: palette.accentALit,
        bDark: palette.accentADark,
      }
    : {
        p: palette,
        a: palette.accentA,
        aLit: palette.accentALit,
        aDark: palette.accentADark,
        b: palette.accentB,
        bLit: palette.accentBLit,
        bDark: palette.accentBDark,
      }

  const bgId = `lhp-bg-${reactId}`
  const shadowId = `lhp-sh-${reactId}`
  const vw = props.wide ? 120 : 90
  const vh = 90
  const baseShiftX = props.wide ? 15 : 0
  const transform = spec.flipX
    ? `translate(${f(baseShiftX + 90 + spec.offsetX)}, ${f(spec.offsetY)}) scale(-1, 1)`
    : `translate(${f(baseShiftX + spec.offsetX)}, ${f(spec.offsetY)})`

  return html`
    <svg
      className="lh-crest-svg lh-poster-svg"
      viewBox=${`0 0 ${vw} ${vh}`}
      width="100%"
      height="100%"
      data-poster-theme=${props.theme}
      data-poster-palette=${palette.id}
      data-poster-flip=${spec.flipX ? '1' : '0'}
      aria-hidden="true"
    >
      <defs>
        <linearGradient id=${bgId} x1="0" y1="0" x2="0.3" y2="1">
          <stop offset="0%" stopColor=${palette.bgTop} />
          <stop offset="100%" stopColor=${palette.bgBot} />
        </linearGradient>
        <radialGradient id=${shadowId} cx="50%" cy="50%" r="50%">
          <stop offset="0%" stopColor=${palette.shadow} stopOpacity="0.46" />
          <stop offset="100%" stopColor=${palette.shadow} stopOpacity="0" />
        </radialGradient>
      </defs>

      <rect x="0" y="0" width=${vw} height=${vh} fill=${`url(#${bgId})`} />
      <rect x="0" y="59" width=${vw} height="31" fill=${palette.floor} />
      <line x1="0" y1="59" x2=${vw} y2="59" stroke=${palette.frame} strokeWidth="0.8" opacity="0.65" />

      ${spec.counterweightMode === 0 && html`
        <rect x="8" y="9" width="11" height="4.2" rx="2.1" fill=${colors.a} opacity="0.9" />
      `}
      ${spec.counterweightMode === 1 && html`
        <circle cx=${vw - 12} cy="12" r="3.6" fill=${colors.b} opacity="0.88" />
        <circle cx=${vw - 20} cy="12" r="2" fill=${palette.inkLeft} opacity="0.45" />
      `}
      ${spec.counterweightMode === 2 && html`
        <rect x="8" y="9" width="4.4" height="4.4" rx="1" fill=${palette.inkLeft} opacity="0.65" />
        <rect x="14.5" y="9" width="4.4" height="4.4" rx="1" fill=${colors.a} opacity="0.88" />
      `}

      <g transform=${transform}>
        ${renderComposition(props.theme, colors, spec.liftScale, shadowId)}
      </g>

      <rect
        x="2"
        y="2"
        width=${vw - 4}
        height=${vh - 4}
        rx="4"
        fill="none"
        stroke=${palette.frame}
        strokeWidth="1.2"
        opacity="0.72"
      />
    </svg>
  `
}
