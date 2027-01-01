import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { build, type Plugin, type Rollup } from 'vite'

/** Served at /dashboard/sw.js: a worker's scope is the folder of its script. */
const SERVICE_WORKER_FILE = 'sw.js'
const SERVICE_WORKER_ENTRY = fileURLToPath(new URL('../src/sw/service-worker.ts', import.meta.url))
const SERVICE_WORKER_GLOBAL = 'mascDashboardServiceWorker'
const RECONNECT_ENTRY = fileURLToPath(new URL('../src/sw/offline-reconnect.ts', import.meta.url))

// Public files copied verbatim by Vite are outside the output bundle.
// Supply the exact names of the cacheable build outputs to the worker.
// Include their bytes in the version, even if the file name stays put.
function assetCache(bundle: Rollup.OutputBundle) {
  const hash = createHash('sha256')
  hash.update(readFileSync(SERVICE_WORKER_ENTRY, 'utf8'))
  const assets: string[] = []
  for (const fileName of Object.keys(bundle).sort()) {
    hash.update('\0')
    hash.update(fileName)
    const output = bundle[fileName]
    if (!output || !/^assets\/[^/\\?#]+\.(js|css|woff2|svg|webp|png|wasm)$/.test(fileName)) continue
    const bytes = output.type === 'chunk' ? output.code : output.source
    hash.update('\0')
    hash.update(bytes)
    assets.push(encodeURI(fileName))
  }
  return { assets, version: hash.digest('hex').slice(0, 12) }
}

function onlyChunkCode(output: Rollup.RollupOutput): string {
  const chunks = output.output.filter((item): item is Rollup.OutputChunk => item.type === 'chunk')
  const [chunk, ...rest] = chunks
  if (chunk === undefined || rest.length > 0) {
    throw new Error(`Expected the service worker build to give one chunk, got ${chunks.length}.`)
  }
  return chunk.code
}

// The service worker runs without the page. Its offline page must work
// without any additional network requests for code, including the
// readiness decoder shared with the dashboard.
async function classicScript(entry: string, name: string, define: Record<string, string> = {}): Promise<string> {
  const result = await build({
    configFile: false,
    publicDir: false,
    logLevel: 'warn',
    define: {
      'process.env.NODE_ENV': JSON.stringify('production'),
      ...define,
    },
    build: {
      write: false,
      emptyOutDir: false,
      sourcemap: false,
      lib: { entry, formats: ['iife'], name, fileName: () => name + '.js' },
    },
  })
  if (!('output' in result) && !Array.isArray(result)) {
    throw new Error(`Expected the ${name} build to return its output.`)
  }
  const outputs = Array.isArray(result) ? result : [result]
  const [output, ...others] = outputs
  if (output === undefined || others.length > 0) {
    throw new Error(`Expected one output for ${name}, got ${outputs.length}.`)
  }
  return onlyChunkCode(output)
}

export function serviceWorkerPlugin(): Plugin {
  return {
    apply: 'build',
    name: 'masc-dashboard-service-worker',
    async generateBundle(_options, bundle) {
      const { assets, version } = assetCache(bundle)
      const reconnect = await classicScript(RECONNECT_ENTRY, 'mascOfflineReconnect')
      if (!reconnect.trim() || /<\/script/i.test(reconnect)) this.error('The inline reconnect script is empty or closes its script tag.')
      const source = await classicScript(SERVICE_WORKER_ENTRY, SERVICE_WORKER_GLOBAL, {
        __MASC_SW_CACHE_VERSION__: JSON.stringify(version),
        __MASC_SW_BUILD_ASSETS__: JSON.stringify(assets),
        __MASC_SW_RECONNECT_SCRIPT__: JSON.stringify(reconnect),
      })
      this.emitFile({ type: 'asset', fileName: SERVICE_WORKER_FILE, source })
    },
  }
}
