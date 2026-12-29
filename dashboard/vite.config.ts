import { execFileSync } from 'node:child_process'
import { lstatSync, readFileSync, realpathSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { defineConfig, type HtmlTagDescriptor, type Plugin } from 'vite'
import tailwindcss from '@tailwindcss/vite'
import { sourceContextPlugin } from './dev/source-context-plugin'
import { keeperChunk } from './dev/keeper-chunks'
import { dashboardRelayPlugin } from './dev/relay-plugin'
import { persistedDocumentsPlugin } from './dev/persisted-documents-plugin'
import { remoteMcpPlugin } from './dev/remote-mcp'
import { serviceWorkerPlugin } from './dev/service-worker-plugin'
import { soundProgramPlugin } from './dev/sound-program-plugin'
import { visualizer } from 'rollup-plugin-visualizer'

const dashboardBasePath = '/dashboard/'
const dashboardVendorChunkName = 'vendor'
// On a cold Keeper visit, small imports compete with the account reads.
// Rollup applies this target before minification to the remaining shared code.
const sharedChunkTargetBytes = 16 * 1024

function normalizeModuleId(id: string): string {
  return id.replace(/\\/g, '/')
}

function chunkByPackage(id: string, packageNames: string[]): boolean {
  return packageNames.some(packageName =>
    id.includes(`/node_modules/${packageName}/`),
  )
}

function dashboardAssetHref(fileName: string): string {
  return `${dashboardBasePath}${fileName}`
}

function dashboardVendorPreloadTag(fileName: string): HtmlTagDescriptor {
  return {
    tag: 'link',
    attrs: {
      crossorigin: '',
      href: dashboardAssetHref(fileName),
      rel: 'modulepreload',
    },
    injectTo: 'head',
  }
}

function dashboardModulePreloadContractPlugin(): Plugin {
  return {
    apply: 'build',
    name: 'masc-dashboard-modulepreload-contract',
    enforce: 'post',
    transformIndexHtml: {
      order: 'post',
      handler(_html, ctx) {
        const bundle = ctx.bundle
        if (!bundle) {
          this.error('Expected Vite to provide the dashboard output bundle while transforming index.html.')
        }

        const vendorChunkFiles: string[] = []
        for (const output of Object.values(bundle)) {
          if (output.type === 'chunk' && output.name === dashboardVendorChunkName) {
            vendorChunkFiles.push(output.fileName)
          }
        }

        if (vendorChunkFiles.length !== 1) {
          this.error(`Expected exactly one ${dashboardVendorChunkName} chunk for dashboard HTML preloads.`)
        }

        const vendorChunkFile = vendorChunkFiles[0]
        if (!vendorChunkFile) {
          this.error(`Expected a file name for the ${dashboardVendorChunkName} chunk.`)
        }

        return [dashboardVendorPreloadTag(vendorChunkFile)]
      },
    },
  }
}

// Emit the marker with the bundle itself: pnpm build, Docker, and the shell
// wrapper all run Vite, whose emptyOutDir removes any previous marker.
// Time is diagnostic; source_commit is declared only for a clean checkout,
// while source_identity uses lib/build_commit/probe-commit.sh so local builds
// from modified checkouts declare the same identity as the server binary.
//
// The identity read when the build starts also goes into the JS as
// __MASC_SOURCE_IDENTITY__, the GraphQL client version the Dashboard sends
// (RFC the-registry-knows-who-reads-each-field §3.4). If the source changes
// during the build the marker says null but the JS keeps the start value, so
// that value serves the header only. `vite serve` builds nothing: null.
function dashboardBuildStampPlugin(): Plugin {
  const cwd = fileURLToPath(new URL('..', import.meta.url))
  const objectIdPattern = /^[0-9a-f]{40}([0-9a-f]{24})?$/
  const modifiedStatePattern = /^modified:[0-9a-f]{40}([0-9a-f]{24})?$/
  type BuildSourceDeclaration = {
    sourceCommit: string | null
    sourceIdentity: string
  }
  const hasGitMarker = (dir: string): boolean => {
    try {
      lstatSync(join(dir, '.git'))
      return true
    } catch {
      return false
    }
  }
  const probeSourceIdentity = (): BuildSourceDeclaration | null => {
    try {
      const canonicalRoot = realpathSync(cwd)
      const probeScript = join(canonicalRoot, 'lib/build_commit/probe-commit.sh')
      let inGitWorktree = false
      try {
        const gitTop = execFileSync('git', ['rev-parse', '--show-toplevel'], {
          cwd: canonicalRoot,
          encoding: 'utf8',
          stdio: ['ignore', 'pipe', 'ignore'],
        }).trim()
        if (realpathSync(gitTop) !== canonicalRoot) {
          return null
        }
        inGitWorktree = true
      } catch {
        // Fail closed if .git exists here yet git failed (e.g. broken .git or
        // safe.directory refusal); only a non-Git build tree may read ambient
        // MASC_BUILD_COMMIT + MASC_BUILD_SOURCE_STATE variables.
        if (hasGitMarker(canonicalRoot)) {
          return null
        }
      }
      const env: NodeJS.ProcessEnv = { ...process.env }
      if (inGitWorktree) {
        delete env.MASC_BUILD_COMMIT
        delete env.MASC_BUILD_COMMIT_UNIX_TS
        delete env.MASC_BUILD_SOURCE_STATE
      }
      const raw = execFileSync('sh', [probeScript, '--print-env'], {
        cwd: canonicalRoot,
        encoding: 'utf8',
        env,
        stdio: ['ignore', 'pipe', 'ignore'],
      })
      let commit = ''
      let state = ''
      for (const line of raw.split(/\r?\n/)) {
        if (line.startsWith('MASC_BUILD_COMMIT=')) {
          commit = line.slice('MASC_BUILD_COMMIT='.length).trim()
        } else if (line.startsWith('MASC_BUILD_SOURCE_STATE=')) {
          state = line.slice('MASC_BUILD_SOURCE_STATE='.length).trim()
        }
      }
      if (!objectIdPattern.test(commit)) return null
      if (state === 'clean') {
        return { sourceCommit: commit, sourceIdentity: `${commit}/clean` }
      }
      if (modifiedStatePattern.test(state)) {
        return { sourceCommit: null, sourceIdentity: `${commit}/${state}` }
      }
      return null
    } catch {
      return null
    }
  }
  let startedFrom: BuildSourceDeclaration | null = null
  return {
    name: 'masc-dashboard-build-stamp',
    config(_config, { command }) {
      startedFrom = command === 'build' ? probeSourceIdentity() : null
      return {
        define: { __MASC_SOURCE_IDENTITY__: JSON.stringify(startedFrom?.sourceIdentity ?? null) },
      }
    },
    generateBundle() {
      const finishedAt = probeSourceIdentity()
      const matched =
        startedFrom !== null
        && finishedAt !== null
        && startedFrom.sourceIdentity === finishedAt.sourceIdentity
          ? startedFrom
          : null
      this.emitFile({
        type: 'asset',
        fileName: '.build-identity.json',
        source: `${JSON.stringify({
          schema: 'masc.dashboard-build.v1',
          source_commit: matched?.sourceCommit ?? null,
          source_identity: matched?.sourceIdentity ?? null,
        })}\n`,
      })
      this.emitFile({
        type: 'asset',
        fileName: '.build-stamp',
        source: `${new Date().toISOString()}\n`,
      })
    },
  }
}

export default defineConfig(({ command }) => {
  const proxyTarget = process.env.MASC_DASHBOARD_PROXY_TARGET
  if (command === 'serve' && !proxyTarget) {
    throw new Error('MASC_DASHBOARD_PROXY_TARGET is required for `vite serve`.')
  }

  const bundleReport = process.env.BUNDLE_REPORT === '1'
  const reportPlugins = bundleReport
    ? [
        visualizer({
          filename: '../assets/dashboard/bundle-report.html',
          template: 'treemap',
          gzipSize: true,
          brotliSize: true,
          open: false,
        }),
      ]
    : []

  return {
    plugins: [
      {
        name: 'observe-gp-in-browser-fixture',
        enforce: 'pre',
        transform(code, id) {
          if (!id.endsWith('/alphaTab.core.mjs')) return
          return code + '\nglobalThis.__measureGP?.({Inflater,XmlDocument,GpifParser,ScoreLoader,ScoreRenderer});\n'
        },
      },
      sourceContextPlugin(),
      dashboardRelayPlugin(),
      remoteMcpPlugin(),
      tailwindcss(),
      ...reportPlugins,
      dashboardModulePreloadContractPlugin(),
      dashboardBuildStampPlugin(),
      persistedDocumentsPlugin(),
      serviceWorkerPlugin(),
      soundProgramPlugin(),
      {
        name: 'music-encoder-notices',
        apply: 'build',
        generateBundle() {
          const entry = import.meta.resolve('@cp949/wasm-media-encoders')
          const notices = ['LICENSE', 'THIRD-PARTY-LICENSES'].map(name =>
            readFileSync(new URL('../../' + name, entry), 'utf8'))
          this.emitFile({
            type: 'asset', fileName: 'music-codec-licenses.txt',
            source: ['https://github.com/cp949/wasm-media-encoders', ...notices].join('\n\n'),
          })
        },
      },
    ],
    base: dashboardBasePath,
    build: {
      outDir: '../assets/dashboard',
      emptyOutDir: true,
      sourcemap: 'hidden',
      modulePreload: {
        resolveDependencies(_url, deps, { hostType }) {
          if (hostType === 'html') return []
          return deps
        },
        polyfill: false,
      },
      rollupOptions: {
        output: {
          experimentalMinChunkSize: sharedChunkTargetBytes,
          // Keep runtime helpers with their consumers. Otherwise a helper
          // used by vendor can land in a UI chunk that itself imports React.
          onlyExplicitManualChunks: false,
          manualChunks(id, graph) {
            const normalizedId = normalizeModuleId(id)
            if (chunkByPackage(normalizedId, ['react', 'react-dom', 'react-relay', 'relay-runtime', 'scheduler', 'htm', '@preact/signals-react', '@preact/signals-core', 'use-sync-external-store'])) {
              return 'vendor'
            }
            if (chunkByPackage(normalizedId, ['lucide-react'])) {
              return 'icons'
            }
            if (chunkByPackage(normalizedId, ['uplot'])) {
              return 'charts'
            }
            if (chunkByPackage(normalizedId, ['@tanstack/react-table', '@tanstack/table-core', '@tanstack/virtual-core'])) {
              return 'table'
            }
            if (chunkByPackage(normalizedId, ['marked', 'dompurify', 'diff'])) {
              return 'markdown'
            }
            return keeperChunk(id, graph)
          },
        },
      },
    },
    // An audio thread has no importScripts, which the default format needs under `vite serve`.
    worker: { format: 'es' },
    server: proxyTarget
      ? {
          proxy: {
            '/health': proxyTarget,
            '/api': proxyTarget,
            '/shared/artifacts/': proxyTarget,
            '/graphql': proxyTarget,
            // core/auth.ts reads /auth/session and logs out through /auth/logout.
            '/auth': proxyTarget,
            '/mcp': { target: proxyTarget, changeOrigin: true },
          },
        }
      : undefined,
  }
})
