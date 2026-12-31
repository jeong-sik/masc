import type { Rollup } from 'vite'

type Graph = Parameters<Rollup.GetManualChunk>[1]

// Use only static imports. A screen behind another click owns a separate load.
function dependencies(graph: Graph, roots: Iterable<string>): Set<string> {
  const reached = new Set(roots)
  for (const id of reached) {
    const info = graph.getModuleInfo(id)
    if (info) for (const entry of info.importedIds) reached.add(entry)
  }
  return reached
}

const workspacePath = '/src/workspaces/'
const keeperPath = workspacePath + 'keepers/'

function isInitialCoreModule(id: string): boolean {
  return id.includes('/dashboard/src/core/')
    || id.includes('/dashboard/src/routes/')
    || id.includes('/dashboard/src/lib/')
    || id.includes('/dashboard/src/config/')
    || id.endsWith('/dashboard/src/api/core.ts')
    || id.endsWith('/dashboard/src/workspaces/settings/settings-page-titles.ts')
}

function isKeeperConnectorModule(id: string): boolean {
  const file = id.slice(id.lastIndexOf('/') + 1)
  return id.includes(keeperPath)
    && (file.startsWith('connector-')
      || file.startsWith('browser-run')
      || file.startsWith('mac-run')
      || file.startsWith('step-run')
      || file.startsWith('tool-run'))
}

function keeperChunks(graph: Graph): ReadonlyMap<string, string> {
  const ids = [...graph.getModuleIds()]
  const registry = ids.find(id => id.endsWith(workspacePath + 'registry.ts'))
  const routes = registry && graph.getModuleInfo(registry)
  const keeper = routes && routes.dynamicallyImportedIds.find(id => id.endsWith(keeperPath + 'index.ts'))
  if (!routes || !keeper) throw new Error('The workspace registry must provide the Keeper entry')
  const keeperInfo = graph.getModuleInfo(keeper)
  const chatTab = keeperInfo?.dynamicallyImportedIds.find(id => id.endsWith(keeperPath + 'keeper-chat-tab.ts'))
    ?? routes.dynamicallyImportedIds.find(id => id.endsWith(keeperPath + 'keeper-chat-tab.ts'))

  const initial = dependencies(graph, ids.filter(id =>
    id.endsWith('/dashboard/src/main.ts') || graph.getModuleInfo(id)?.isEntry))
  const shared = new Map<string, string>()

  // Split the initial boot closure into strictly acyclic platform `core`
  // (auth, transport, observer, Relay env, router, pure libs) and shell `app-core`.
  // Both load in parallel from index.html with zero extra waterfall hops.
  for (const id of initial) {
    if (!id.includes('/dashboard/src/') || id.includes('/node_modules/')) continue
    if (id.endsWith('/dashboard/src/main.ts')) continue
    if (isInitialCoreModule(id)) {
      shared.set(id, 'core')
    } else {
      shared.set(id, 'app-core')
    }
  }

  // Track both the Keepers shell (`keepers/index.ts`) and its default Chat tab
  // (`keeper-chat-tab.ts`) so shared cross-workspace helpers stay coalesced into
  // `keeper-shared-*` / `keeper-lazy-*` instead of fragmenting into dozens of tiny chunks.
  const keeperShell = dependencies(graph, [keeper])
  const keeperChat = chatTab ? dependencies(graph, [chatTab]) : new Set<string>()
  const pending = new Map<string, Set<string>>()
  for (const id of new Set([...keeperShell, ...keeperChat])) {
    if (!initial.has(id) && id.includes('/dashboard/src/') && !id.includes('/node_modules/')) {
      pending.set(id, new Set())
    }
  }

  // Give a shared dependency to the smallest entry that loads it directly.
  // Putting all of them in the Keeper chunk pulls chat into account settings.
  const direct = new Set(routes.dynamicallyImportedIds)
  const entries = [...direct].filter(id => !id.includes(keeperPath))
    .map(id => dependencies(graph, [id]))
    .sort((a, b) => a.size - b.size)
  entries.forEach((modules, index) => {
    for (const id of modules) {
      if (pending.delete(id)) shared.set(id, 'keeper-shared-' + index)
    }
  })

  // The remaining imports are private to Keepers or shared only with lazy
  // views. Group those by workspace count, apart from direct route imports.
  for (const root of ids) {
    if (direct.has(root) || root.includes(keeperPath) || !graph.getModuleInfo(root)?.dynamicImporters.length) continue
    const workspace = root.split(workspacePath)[1]?.split('/')[0] ?? 'other'
    for (const id of dependencies(graph, [root])) pending.get(id)?.add(workspace)
  }
  for (const [id, workspaces] of pending) {
    if (workspaces.size) {
      shared.set(id, 'keeper-lazy-' + workspaces.size)
    } else if (keeperShell.has(id)) {
      shared.set(id, 'keepers')
    } else if (isKeeperConnectorModule(id)) {
      shared.set(id, 'keeper-chat-connectors')
    } else {
      shared.set(id, 'keeper-chat-tab')
    }
  }
  return shared
}

// Rollup provides one graph per output, including rebuilds in watch mode.
const buckets = new WeakMap<Graph, ReadonlyMap<string, string>>()
export const keeperChunk: Rollup.GetManualChunk = (id, graph) => {
  if (!id.includes('/dashboard/src/')) return
  let chunks = buckets.get(graph)
  if (!chunks) {
    chunks = keeperChunks(graph)
    buckets.set(graph, chunks)
  }
  return chunks.get(id)
}
