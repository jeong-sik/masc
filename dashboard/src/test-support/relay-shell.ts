import { render, type RenderOptions, type RenderResult } from '@testing-library/react'
import type { ReactNode } from 'react'
import { RelayEnvironmentProvider } from 'react-relay'
import { sessionEpoch } from '../core/auth'
import { getRelayEnvironment } from '../core/relay-environment'
import { html } from '../lib/html'

function RelayShell(props: { readonly children?: ReactNode }) {
  void sessionEpoch.value
  return html`<${RelayEnvironmentProvider} environment=${getRelayEnvironment()}>${props.children}<//>`
}

/**
 * Draws a screen inside the Relay environment `app.ts` gives it: one per
 * session, replaced when the session changes. To draw again, call this with
 * the same `container`; React Testing Library's `rerender` would leave the
 * environment out, so it is not handed back.
 */
export function renderInShell(
  screen: ReactNode,
  options?: Pick<RenderOptions, 'container'>,
): Omit<RenderResult, 'rerender'> {
  return render(html`<${RelayShell}>${screen}<//>`, options)
}
