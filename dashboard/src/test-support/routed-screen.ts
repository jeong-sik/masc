import type { ComponentType, ReactElement } from 'react'
import { h } from '../lib/html'
import { currentRoute, type ResolvedRoute } from '../routes/router'

type ScreenRoute = { readonly route: ResolvedRoute }

interface RoutedScreenProps {
  /** A screen that takes the address in `route`. */
  readonly screen: ComponentType<ScreenRoute & Readonly<Record<string, unknown>>>
  readonly [prop: string]: unknown
}

/**
 * Draws a screen the way the workspace host draws the current one: `route` is the router's address, and the
 * screen is drawn again whenever the address moves. The other props go to the screen as the test gives them.
 *
 * For templates: `<${RoutedScreen} screen=${ToolsTab} subroute="tools" />`. A template checks no props, and
 * neither does this. A typed `h()` call uses `routed` below.
 */
export function RoutedScreen({ screen, ...props }: RoutedScreenProps): ReactElement {
  return h(screen, { ...props, route: currentRoute.value })
}

function Routed({ draw }: { readonly draw: (route: ResolvedRoute) => ReactElement }): ReactElement {
  return draw(currentRoute.value)
}

/** `h(screen, props)` with `route` filled in from the router, as `RoutedScreen` does; the other props are checked. */
export function routed<P extends object>(screen: ComponentType<NoInfer<P> & ScreenRoute>, props: P): ReactElement {
  return h(Routed, { draw: (route: ResolvedRoute) => h(screen, { ...props, route }) })
}
