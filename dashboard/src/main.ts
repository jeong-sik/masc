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
import { resolveCopy } from './lib/copy'
import { ensureLookThemeLoaded } from './lib/look-theme-loader'
import { PICTURE_NAMES, type PictureId } from './lib/picture-names'
import { initUserPrefs, pictureChoice } from './lib/user-prefs'
import { pushShellToast, shellToasts } from './shell/shell-state'

const INITIAL_LOOK_TIMEOUT_MS = 2_000
let lookErrorToastId: number | null = null

function notifyLookLoadError(look: PictureId): void {
  if (shellToasts.peek().some(({ id }) => id === lookErrorToastId)) return
  const name = resolveCopy(PICTURE_NAMES[look])
  lookErrorToastId = pushShellToast(
    resolveCopy({
      ko: `${name} 테마 스타일을 불러오지 못했습니다. 새로고침하면 다시 시도합니다.`,
      en: `Could not load the ${name} theme stylesheet. Reload to try again.`,
    }),
    'error',
    0,
    {
      label: resolveCopy({ ko: '새로고침', en: 'Reload' }),
      run: () => window.location.reload(),
    },
  )
}

initUserPrefs({ onLookLoadError: notifyLookLoadError })

async function waitForInitialLook(look: PictureId): Promise<void> {
  let timer: ReturnType<typeof setTimeout> | undefined
  try {
    await Promise.race([
      ensureLookThemeLoaded(look),
      new Promise<void>((resolve) => {
        timer = setTimeout(resolve, INITIAL_LOOK_TIMEOUT_MS)
      }),
    ])
  } catch {
    // Fail open so the dashboard still renders with base tokens if a look stylesheet fails.
  } finally {
    if (timer !== undefined) clearTimeout(timer)
  }
}

async function mountDashboard(): Promise<void> {
  const initialLook = pictureChoice().artwork
  if (initialLook !== null) {
    await waitForInitialLook(initialLook)
  }

  const root = document.getElementById('app')
  if (root) {
    createRoot(root).render(html`<${App} />`)
  }
}

void mountDashboard()
