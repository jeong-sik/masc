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
import { initUserPrefs } from './lib/user-prefs'

initUserPrefs()

const root = document.getElementById('app')
if (root) {
  createRoot(root).render(html`<${App} />`)
}
