import './styles/tokens.generated.css'
import './styles/base.css'
import './styles/primitives.css'
import './styles/shell.css'
import './styles/server-boot.css'
import './styles/charts.css'
import './styles/chat.css'
import './styles/surfaces.css'
import './styles/user-prefs.css'
import './styles/looks/index.css'

import { createRoot } from 'react-dom/client'
import { html } from './lib/html'
import { App } from './app'
import { ensureLookThemeLoaded } from './lib/look-theme-loader'
import { initUserPrefs, pictureChoice } from './lib/user-prefs'

initUserPrefs()

async function mountDashboard(): Promise<void> {
  const initialLook = pictureChoice().artwork
  if (initialLook !== null) {
    try {
      await ensureLookThemeLoaded(initialLook)
    } catch {
      // Fail open so the dashboard still renders with base tokens if a look stylesheet fails.
    }
  }

  const root = document.getElementById('app')
  if (root) {
    createRoot(root).render(html`<${App} />`)
  }
}

void mountDashboard()
