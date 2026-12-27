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

function keeperChunks(graph: Graph): ReadonlyMap<string, string> {
  const ids = [...graph.getModuleIds()]
  const registry = ids.find(id => id.endsWith(workspacePath + 'registry.ts'))
  const routes = registry && graph.getModuleInfo(registry)
  const keeper = routes && routes.dynamicallyImportedIds.find(id => id.endsWith(keeperPath + 'index.ts'))
  if (!routes || !keeper) throw new Error('The workspace registry must provide the Keeper entry')

  const initial = dependencies(graph, ids.filter(id =>
    id.endsWith('/dashboard/src/main.ts') || graph.getModuleInfo(id)?.isEntry))
  const pending = new Map<string, Set<string>>()
  for (const id of dependencies(graph, [keeper])) {
    if (!initial.has(id) && id.includes('/dashboard/src/') && !id.includes('/node_modules/')) {
      pending.set(id, new Set())
    }
  }

  // Give a shared dependency to the smallest entry that loads it directly.
  // Putting all of them in the Keeper chunk pulls chat into account settings.
  const shared = new Map<string, string>()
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
    shared.set(id, workspaces.size ? 'keeper-lazy-' + workspaces.size : 'keepers')
  }
  return shared
}

// Rollup provides one graph per output, including rebuilds in watch mode.
const buckets = new WeakMap<Graph, ReadonlyMap<string, string>>()
export const keeperChunk: Rollup.GetManualChunk = (id, graph) => {
  if (id.endsWith('/dashboard/src/app.ts')) return 'app-core'
  if (!id.includes('/dashboard/src/')) return
  let chunks = buckets.get(graph)
  if (!chunks) {
    chunks = keeperChunks(graph)
    buckets.set(graph, chunks)
  }
  return chunks.get(id)
}
