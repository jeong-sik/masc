/** What the server says of an act on a Keeper's memory it took (`Server_dashboard_http_keeper_memory_act.handle_post`). */
export function memoryActAnswer(
  url: string,
  sent: unknown,
  store: { readonly store: 'open' | 'booting' | 'no_writer' } | { readonly store: 'stopped'; readonly stopped: string },
): Record<string, unknown> {
  const keeper = /\/keepers\/([^/]+)\/memory\/act/.exec(url)?.[1]
  return { ok: true, keeper: decodeURIComponent(keeper ?? ''), action: (sent as { readonly action: string }).action, ...store }
}
