import { render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { authSession } from '../../core/auth'
import { html } from '../../lib/html'
import { resolveRoute } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { SETTINGS_PAGES, settingsPageOf } from './settings-catalog'
import { SettingsLink } from './settings-link'

const before = authSession.peek()
afterEach(() => { authSession.value = before })

describe('SettingsLink', () => {
  it.each(SETTINGS_PAGES.map((page) => page.id))('opens the %s page for an administrator', (page) => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const href = render(html`<${SettingsLink} page=${page} />`).getByRole('link').getAttribute('href')!
    expect(settingsPageOf(resolveRoute(href.slice(1)))?.id).toBe(page)
  })

  it('shows nothing to a member who may not open the settings', () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    expect(render(html`<${SettingsLink} page="keepers" />`).queryByRole('link')).toBeNull()
  })
})
