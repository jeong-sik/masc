import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { build, type Plugin, type Rollup } from 'vite'

/** Served at /dashboard/sw.js: a worker's scope is the folder of its script. */
const SERVICE_WORKER_FILE = 'sw.js'
const SERVICE_WORKER_ENTRY = fileURLToPath(new URL('../src/sw/service-worker.ts', import.meta.url))
const SERVICE_WORKER_GLOBAL = 'mascDashboardServiceWorker'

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

/**
 * Builds the service worker into one classic script and adds it to the
 * dashboard bundle under a fixed name.
 *
 * It is a build of its own, not a second input of the page's build: Rollup
 * moves a module both inputs import into a shared chunk, and the worker would
 * then have to import it, which only a worker registered as a module can do.
 * One classic script registers wherever service workers do.
 */
export function serviceWorkerPlugin(): Plugin {
  return {
    apply: 'build',
    name: 'masc-dashboard-service-worker',
    async generateBundle(_options, bundle) {
      const { assets, version } = assetCache(bundle)
      const result = await build({
        configFile: false,
        publicDir: false,
        logLevel: 'warn',
        // Library mode leaves `process.env` as it is, and a worker has no
        // `process`: a dependency that reads it would stop the worker loading.
        define: {
          'process.env.NODE_ENV': JSON.stringify('production'),
          __MASC_SW_CACHE_VERSION__: JSON.stringify(version),
          __MASC_SW_BUILD_ASSETS__: JSON.stringify(assets),
        },
        build: {
          write: false,
          emptyOutDir: false,
          sourcemap: false,
          lib: {
            entry: SERVICE_WORKER_ENTRY,
            formats: ['iife'],
            name: SERVICE_WORKER_GLOBAL,
            fileName: () => SERVICE_WORKER_FILE,
          },
        },
      })
      if (!('output' in result) && !Array.isArray(result)) {
        this.error('Expected the service worker build to return its output.')
      }
      const outputs = Array.isArray(result) ? result : [result]
      const [output, ...others] = outputs
      if (output === undefined || others.length > 0) {
        this.error(`Expected one service worker output, got ${outputs.length}.`)
      }
      this.emitFile({ type: 'asset', fileName: SERVICE_WORKER_FILE, source: onlyChunkCode(output) })
    },
  }
}
