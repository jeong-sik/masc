import { useId, useRef, useState, type MouseEvent, type ReactElement } from 'react'
import { createPortal } from 'react-dom'
import { DialogOverlay } from '../components/common/dialog'
import { PaletteFiles } from '../components/palette-files'
import { ThemeChoices } from '../components/theme-choices'
import { selectedChoice } from '../lib/local-palettes'
import { resolveCopy } from '../lib/copy'
import { html } from '../lib/html'
import { preventRepeatedEnter } from '../lib/keyboard'
import { userPrefs } from '../lib/user-prefs'
import { ShellIcon } from './icons'

export function ThemePicker(): ReactElement {
  const [open, setOpen] = useState(false)
  const selected = useRef<HTMLButtonElement>(null)
  const title = useId()
  const name = resolveCopy(selectedChoice(userPrefs.value).name)
  const label = resolveCopy({ ko: '테마', en: 'Theme' })
  const close = () => setOpen(false)
  return html`
    <button type="button" className="ap-top-btn dl-trigger" aria-haspopup="dialog"
      aria-expanded=${open} aria-label=${`${label} · ${name}`} title=${`${label} · ${name}`}
      onKeyDown=${preventRepeatedEnter} onClick=${(event: MouseEvent<HTMLButtonElement>) => {
        // Safari leaves focus on the previous control after a pointer press.
        event.currentTarget.focus({ preventScroll: true })
        setOpen(true)
      }}>
      <${ShellIcon} name="palette" size=${16} />
      <span className="ap-top-label">${label}</span>
    </button>
    ${open && createPortal(html`
      <${DialogOverlay} labelledBy=${title} initialFocusRef=${selected} onClose=${close}
        overlayClass="dl-backdrop" panelClass="dl-gallery">
        <header className="dl-heading">
          <h2 id=${title}>${resolveCopy({ ko: '대시보드 테마', en: 'Dashboard theme' })}</h2>
          <button className="btn-ghost dl-close" type="button" onClick=${close}
            aria-label=${resolveCopy({ ko: '닫기', en: 'Close' })}><${ShellIcon} name="x" /></button>
        </header>
        <div className="dl-gallery-body">
          <${ThemeChoices} selectedRef=${selected} onChoose=${close} />
          <${PaletteFiles} />
        </div>
      <//>
    `, document.body)}
  `
}
