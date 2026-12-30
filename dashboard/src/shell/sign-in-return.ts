/** The screen that somebody signed in from comes back once they have signed in. */

import { workspaceStorageKey } from '../core/auth'
import { currentRoute, navigate, routeAddress } from '../routes/router'

/** Signing in with Google or GitHub leaves the page, so the tab keeps the address and not the page. */
const RETURN_ADDRESS_KEY = 'masc.shell.sign_in_return'

/** The account that was signed in last in this tab. The screen that it left is not for another one. */
const LAST_ACCOUNT_KEY = 'masc.shell.last_account'

/** Called by everything that leads to a sign-in, before it does. */
export function keepScreenForSignIn(): void {
  const route = currentRoute.peek()
  try {
    // The account screen is where people sign in: the screen that led there stays the one to come back to.
    const key = workspaceStorageKey(RETURN_ADDRESS_KEY)
    if (route.workspace === 'account' && window.sessionStorage.getItem(key) !== null) return
    window.sessionStorage.setItem(key, routeAddress(route))
  } catch {
    // Without storage, signing in ends on the account screen.
  }
}

/** Somebody has signed in. Leaves the account screen for the screen they came from, if there is one. */
export function returnAfterSignIn(accountId: string): void {
  let address: string | null = null
  try {
    const owner = workspaceStorageKey(LAST_ACCOUNT_KEY)
    const key = workspaceStorageKey(RETURN_ADDRESS_KEY)
    const lastAccount = window.sessionStorage.getItem(owner)
    if (lastAccount === null || lastAccount === accountId) address = window.sessionStorage.getItem(key)
    window.sessionStorage.removeItem(key)
    window.sessionStorage.setItem(owner, accountId)
  } catch {
    return
  }
  if (address !== null && currentRoute.peek().workspace === 'account') navigate(address, { replace: true })
}
