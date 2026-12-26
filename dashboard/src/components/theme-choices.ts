import { useId, type KeyboardEvent, type ReactElement, type RefObject } from 'react'
import { COLOR_THEMES, PICTURE_THEMES, THEMES, isPictureTheme, type ColorTheme, type ThemePreset } from '../lib/appearance-names'
import { resolveCopy } from '../lib/copy'
import { html } from '../lib/html'
import { focusNavigationControl, isUnmodifiedKeyDown, preventRepeatedEnter } from '../lib/keyboard'
import { paletteKey, type LocalPalette } from '../lib/local-palettes'
import { contrastHidesArtwork, updateUserPrefs, userPrefs } from '../lib/user-prefs'

const ILLUSTRATED = ['dark', ...PICTURE_THEMES] as const
const OTHER_COLORS = COLOR_THEMES.filter(id => id !== 'dark')

const THEME_SWATCH: Readonly<Record<Exclude<ColorTheme, 'dark'>, { readonly bg: string; readonly bar: string; readonly accent: string }>> = {
  system: {
    bg: 'linear-gradient(135deg, oklch(0.180 0.020 253) 50%, oklch(0.968 0.007 75) 50%)',
    bar: 'oklch(0.60 0.01 75)',
    accent: 'oklch(0.77 0.135 74)',
  },
  midnight: { bg: 'oklch(0.070 0.004 260)', bar: 'oklch(0.94 0.006 250)', accent: 'oklch(0.74 0.125 242)' },
  ash: { bg: 'oklch(0.195 0.009 245)', bar: 'oklch(0.92 0.008 240)', accent: 'oklch(0.75 0.135 155)' },
  light: { bg: 'oklch(0.968 0.007 75)', bar: 'oklch(0.22 0.010 70)', accent: 'oklch(0.435 0.125 74)' },
  'paper-sepia': { bg: 'oklch(0.955 0.020 82)', bar: 'oklch(0.24 0.024 62)', accent: 'oklch(0.47 0.145 74)' },
}

/** Between rows of different widths follow the closest centre, including after a resize. */
function moveFocus(event: KeyboardEvent<HTMLDivElement>): void {
  const target = event.target
  if (!(target instanceof HTMLButtonElement) || !target.hasAttribute('data-theme-option') || !isUnmodifiedKeyDown(event)) return
  const selector = 'button[data-theme-option]'
  if (event.key !== 'ArrowUp' && event.key !== 'ArrowDown') {
    focusNavigationControl(event, selector, 'horizontal')
    return
  }
  event.preventDefault()
  const origin = target.getBoundingClientRect()
  const direction = event.key === 'ArrowUp' ? -1 : 1
  let best: HTMLButtonElement | null = null
  let row = Infinity
  let distance = Infinity
  for (const option of event.currentTarget.querySelectorAll<HTMLButtonElement>(selector)) {
    const rect = option.getBoundingClientRect()
    const dy = (rect.top - origin.top) * direction
    const dx = Math.abs((rect.left + rect.width / 2) - (origin.left + origin.width / 2))
    if (dy > 0 && (dy < row || (dy === row && dx < distance))) {
      best = option
      row = dy
      distance = dx
    }
  }
  best?.focus()
}

function preview(theme: ThemePreset): ReactElement {
  if (theme === 'dark' || isPictureTheme(theme)) {
    return html`<span className="dl-print" aria-hidden="true"></span>`
  }
  const swatch = THEME_SWATCH[theme]
  return html`
    <span className="up-swatch-preview" style=${{ background: swatch.bg }} aria-hidden="true">
      <span className="up-swatch-bar" style=${{ background: swatch.bar }} />
      <span className="up-swatch-bar up-swatch-bar--short" style=${{ background: swatch.accent }} />
    </span>
  `
}

interface ThemeChoicesProps {
  readonly selectedRef?: RefObject<HTMLButtonElement | null>
  readonly onChoose?: () => void
}

/** Moving focus visits the samples. Only activation changes the saved theme. */
export function ThemeChoices({ selectedRef, onChoose }: ThemeChoicesProps): ReactElement {
  const { theme: current, palettes } = userPrefs.value
  const contrastNote = useId()
  const hidden = contrastHidesArtwork.value
  const option = (theme: ThemePreset, palette?: LocalPalette) => {
    const key = palette ? paletteKey(palette) : theme
    const selected = current === key
    return html`
      <button
        key=${key}
        ref=${selected ? selectedRef : undefined}
        type="button"
        className="up-theme-swatch"
        data-theme-option=${key}
        aria-pressed=${selected}
        aria-describedby=${hidden && (palette || isPictureTheme(theme)) ? contrastNote : undefined}
        onKeyDown=${preventRepeatedEnter}
        onClick=${() => {
          if (!selected) updateUserPrefs({ theme: key })
          onChoose?.()
        }}
      >
        ${palette ? html`
          <span className="up-swatch-preview" style=${{ backgroundColor: palette.panel }} aria-hidden="true">
            <span className="up-swatch-bar" style=${{ backgroundColor: palette.text }} />
            <span className="up-swatch-bar up-swatch-bar--short" style=${{ backgroundColor: palette.action }} />
          </span>
        ` : preview(theme)}
        <span className="up-swatch-label">
          ${palette?.name ?? resolveCopy(THEMES[theme].name)}
          ${!palette && theme === 'dark' && html`<span className="dl-default">${resolveCopy({ ko: '기본', en: 'Default' })}</span>`}
          ${selected && html`<span className="dl-check" aria-hidden="true">✓</span>`}
        </span>
      </button>
    `
  }
  return html`
    <div className="dl-options" role="group" aria-label=${resolveCopy({ ko: '테마', en: 'Theme' })}
      aria-keyshortcuts="ArrowLeft ArrowRight ArrowUp ArrowDown Home End" onKeyDown=${moveFocus}>
      ${hidden && html`
        <p id=${contrastNote} role="status" className="ap-muted">${resolveCopy({
          ko: '대비 설정을 해제하면 선택한 그림과 팔레트가 다시 보입니다.',
          en: 'Turn off high contrast to see your selected artwork and palette again.',
        })}</p>
      `}
      <div className="dl-pictures">${ILLUSTRATED.map(theme => option(theme))}</div>
      <div className="up-theme-grid">${OTHER_COLORS.map(theme => option(theme))}</div>
      ${palettes.length > 0 && html`
        <div className="up-theme-grid dl-local-grid">${palettes.map(p => option(p.base, p))}</div>
      `}
    </div>
  `
}
