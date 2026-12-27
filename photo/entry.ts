import '@dash/styles/tokens.generated.css'
import '@dash/styles/base.css'
import '@dash/styles/primitives.css'
import '@dash/styles/shell.css'
import '@dash/styles/server-boot.css'
import '@dash/styles/charts.css'
import '@dash/styles/chat.css'
import '@dash/styles/surfaces.css'
import '@dash/styles/user-prefs.css'
import { createRoot } from 'react-dom/client'
import { App } from '@dash/app'
import { authSession } from '@dash/core/auth'
import { html } from '@dash/lib/html'
import { initUserPrefs } from '@dash/lib/user-prefs'
import { designBoardPath } from '@dash/routes/paths'
import { makeSignedInSession } from '@dash/test-support/auth-session'
import { addTallest } from './kept'
import './network'

async function start() {
  if (new URLSearchParams(location.search).has('tallest')) await addTallest()
  authSession.value = makeSignedInSession()
  initUserPrefs()
  if (!location.hash) location.hash = designBoardPath('design-studio')
  createRoot(document.getElementById('app')!).render(html`<${App} />`)
}
void start()
