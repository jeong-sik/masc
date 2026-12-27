import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { gzipSync } from 'node:zlib'
import { chromium, type Browser } from 'playwright'
import { build, type Rollup } from 'vite'
import { afterAll, afterEach, beforeAll, describe, expect, it } from 'vitest'

type ManifestEntry = {
  file?: string
  imports?: string[]
  isEntry?: boolean
  name?: string
}

const outDirs: string[] = []

function groupImports(ids: Iterable<string>, info: (id: string) => Rollup.ModuleInfo | null, target: number) {
  const consumers = new Map<string, Set<string>>()
  const registry = new Set<string>()
  const all = [...ids]
  const files = new Set(all.filter(id => id.includes('/dashboard/src/') && !id.includes('/node_modules/')))
  for (const id of files) {
    if (id.endsWith('/src/workspaces/registry.ts')) {
      for (const entry of info(id)?.dynamicallyImportedIds ?? []) registry.add(entry)
    }
  }
  for (const root of all) {
    const meta = info(root)
    if (!meta || !(meta.isEntry || meta.dynamicImporters.length > 0 || root.endsWith('/dashboard/src/main.ts'))) continue
    const pending = [root]
    while (pending.length > 0) {
      const id = pending.pop()
      if (!id) continue
      const entries = consumers.get(id) ?? new Set<string>()
      if (entries.has(root)) continue
      entries.add(root)
      consumers.set(id, entries)
      const module = info(id)
      if (module) pending.push(...module.importedIds)
    }
  }
  const groups = new Map<string, string>()
  const names = new Map<string, string>()
  if (target >= 9) {
    const keeper = [...files].find(id => id.endsWith('/src/workspaces/keepers/index.ts'))
    if (!keeper || !registry.has(keeper)) throw new Error('missing Keeper route')
    const areas = [...registry].map(id => ({
      id, size: [...consumers.values()].filter(routes => routes.has(id)).length,
    })).sort((a, b) => a.size - b.size)
    for (const id of files) {
      if (id.endsWith('/dashboard/src/app.ts')) groups.set(id, 'app-core')
      const paths = consumers.get(id)
      if (!paths?.has(keeper)) continue
      const users = [...paths]
      if (users.some(root => info(root)?.isEntry || root.endsWith('/dashboard/src/main.ts'))) continue
      const others = users.filter(root => !root.includes('/src/workspaces/keepers/'))
      const primary = others.filter(root => registry.has(root))
      const surfaces = new Set(others.map(root => root.split('/src/workspaces/')[1]?.split('/')[0] ?? 'other'))
      let key = 'keeper'
      if (others.length > 0) {
        if (target === 9) key = 'outside'
        if (target === 10) key = 'primary-' + primary.length
        if (target === 11) key = 'primary-' + primary.sort().join('|')
        if (target === 12) key = primary.length > 0 ? 'primary' : 'secondary'
        if (target === 13) key = 'surfaces-' + surfaces.size
        if (target === 14) key = 'coverage-' + primary.length + '-' + surfaces.size
        if (target === 15) key = 'screen-' + (primary.length > 0 ? primary.sort().join('|') : surfaces.size)
        if (target >= 16) {
          const first = areas.find(area => primary.includes(area.id))?.id
          const singleton = primary.length === 1
          const multi = primary.length > 1
          key = 'secondary-' + surfaces.size
          if (primary.length > 0) {
            if (target === 16) key = singleton ? primary.join('') : 'shared'
            if (target === 17) key = primary.length <= 2 ? primary.sort().join('|') : 'shared'
            if (target === 18) key = singleton ? primary.join('') : 'shared-' + primary.length
            if (target === 19) key = 'first-' + first
            if (target === 20) key = primary.length > 2 ? 'shared' : 'first-' + first
            if (target === 21) key = 'surface-' + primary.map(root => root.split('/src/workspaces/')[1]?.split('/')[0]).sort().join('|')
            if (target === 22) key = multi ? 'first-' + first : primary.join('')
            if (target === 23) key = primary.length <= 2 ? primary.sort().join('|') : 'shared-' + primary.length
          }
        }
      }
      const label = names.get(key) ?? ('keeper-deps-' + names.size)
      groups.set(id, label)
      names.set(key, label)
    }
    return groups
  }
  if (target === 7 || target === 8) {
    for (const id of files) {
      if (id.endsWith('/dashboard/src/app.ts')) groups.set(id, 'app-core')
      if (id.endsWith('/workspaces/keepers/index.ts')) groups.set(id, 'keepers-screen')
      else if (target === 8 && registry.has(id)) {
        groups.set(id, 'screen-' + id.split('/src/workspaces/')[1]?.split('/')[0])
      }
    }
    return groups
  }
  for (const [id, roots] of consumers) {
    // Vite owns the HTML entry module. Moving the bootstrap itself into a
    // manual group drops the index.html manifest entry.
    if (id.endsWith('/dashboard/src/main.ts')) continue
    const owners = [...roots]
    if (owners.some(root => info(root)?.isEntry || root.endsWith('/dashboard/src/main.ts'))) {
      if (files.has(id)) groups.set(id, 'app-core')
      else if (id.startsWith('\0') && !id.includes('/node_modules/')) groups.set(id, 'runtime-support')
      continue
    }
    if (!files.has(id) || roots.size < 2) continue
    const family = (root: string) => root.split('/src/workspaces/')[1]?.split('/')[0] ?? 'other'
    const main = owners.filter(root => registry.has(root))
    const keys = new Set(owners.map(root => {
      if (target === 1) return family(root)
      if (registry.has(root)) return root
      if (target === 2) return 'lazy-' + family(root)
      if (target === 3) return 'lazy'
      if (target === 4 && main.length > 0) return 'lazy'
      return root
    }))
    if (target === 5 || (target === 6 && main.length > 0)) {
      keys.clear()
      keys.add('shared')
    }
    const signature = [...keys].sort().join('|')
    const name = names.get(signature) ?? ('shared-' + names.size)
    names.set(signature, name)
    groups.set(id, name)
  }
  return groups
}

function modulePreloads(html: string): string[] {
  const template = document.createElement('template')
  template.innerHTML = html
  return [...template.content.querySelectorAll('link[rel~="modulepreload"]')].flatMap(link => {
    const href = link.getAttribute('href')
    return href ? [href] : []
  })
}

function manifestEntriesByName(
  manifest: Record<string, ManifestEntry>,
  name: string,
): Array<[string, ManifestEntry]> {
  return Object.entries(manifest).filter(([, entry]) => entry.name === name)
}

function dashboardHrefForManifestEntry(entry: ManifestEntry): string {
  if (!entry.file) throw new Error('manifest entry has no file')
  return `/dashboard/${entry.file}`
}

function staticChunkClosure(
  chunks: Rollup.OutputChunk[],
  entry: Rollup.OutputChunk,
): Rollup.OutputChunk[] {
  const byFileName = new Map(chunks.map(chunk => [chunk.fileName, chunk]))
  const seen = new Set<string>()
  const pending = [entry.fileName]

  while (pending.length > 0) {
    const fileName = pending.pop()
    if (!fileName || seen.has(fileName)) continue
    seen.add(fileName)
    const chunk = byFileName.get(fileName)
    if (chunk) pending.push(...chunk.imports)
  }

  return [...seen].flatMap(fileName => {
    const chunk = byFileName.get(fileName)
    return chunk ? [chunk] : []
  })
}

function isValibotModule(moduleId: string): boolean {
  return moduleId.includes('/node_modules/') && moduleId.includes('/valibot/')
}

function isEffectModule(moduleId: string): boolean {
  return moduleId.includes('/node_modules/') && moduleId.includes('/effect/')
}

describe('dashboard production bundle preloads', () => {
  let browser: Browser
  beforeAll(async () => {
    browser = await chromium.launch({ channel: 'chrome', headless: true })
  })
  afterAll(async () => {
    if (browser) await browser.close()
  })

  afterEach(() => {
    while (outDirs.length > 0) {
      const dir = outDirs.pop()
      if (dir) rmSync(dir, { recursive: true, force: true })
    }
  })

  it.each([0, 16, 17, 18, 19, 20, 21, 22, 23])('loads the shipped modules with grouping %i', async (target) => {
    const outDir = mkdtempSync(join(tmpdir(), 'masc-dashboard-preload-'))
    outDirs.push(outDir)

    // A direct Vite build used to erase the previous stamp while replacing
    // the HTML, leaving a working dashboard that /health called missing.
    writeFileSync(join(outDir, '.build-stamp'), 'previous-build\n')
    const startedAt = Date.now()
    const buildResult = await build({
      configFile: resolve(__dirname, '../vite.config.ts'),
      logLevel: 'silent',
      plugins: [{
        name: 'casebook-measure-workspace-imports',
        outputOptions(output) {
          if (target === 0) return
          const select = output.manualChunks
          if (typeof select !== 'function') throw new Error('no manual chunks')
          let groups: Map<string, string> | undefined
          const manualChunks: typeof select = (id, api) => {
            groups ??= groupImports(api.getModuleIds(), api.getModuleInfo, target)
            return select(id, api) ?? groups.get(id)
          }
          return { ...output, manualChunks }
        },
      }],
      build: {
        outDir,
        rollupOptions: { output: { experimentalMinChunkSize: target === 0 ? 1 : 16384, onlyExplicitManualChunks: target === 0 } },
        emptyOutDir: true,
        manifest: true,
        sourcemap: false,
      },
    })

    const finishedAt = Date.now()
    const stamp = readFileSync(join(outDir, '.build-stamp'), 'utf8').trim()
    const builtAt = Date.parse(stamp)
    expect(builtAt).toBeGreaterThanOrEqual(startedAt)
    expect(builtAt).toBeLessThanOrEqual(finishedAt)

    const identity = JSON.parse(readFileSync(join(outDir, '.build-identity.json'), 'utf8'))
    const repoRoot = resolve(__dirname, '../..')
    const probeEnv = execFileSync('sh', [join(repoRoot, 'lib/build_commit/probe-commit.sh'), '--print-env'], {
      cwd: repoRoot,
      encoding: 'utf8',
    })
    let expectedCommit = ''
    let expectedState = ''
    for (const line of probeEnv.split(/\r?\n/)) {
      if (line.startsWith('MASC_BUILD_COMMIT=')) expectedCommit = line.slice('MASC_BUILD_COMMIT='.length).trim()
      if (line.startsWith('MASC_BUILD_SOURCE_STATE=')) expectedState = line.slice('MASC_BUILD_SOURCE_STATE='.length).trim()
    }
    expect(identity).toEqual({
      schema: 'masc.dashboard-build.v1',
      source_commit: expectedState === 'clean' ? expectedCommit : null,
      source_identity: `${expectedCommit}/${expectedState}`,
    })

    const html = readFileSync(join(outDir, 'index.html'), 'utf8')
    const manifest = JSON.parse(
      readFileSync(join(outDir, '.vite/manifest.json'), 'utf8'),
    ) as Record<string, ManifestEntry>
    const entry = manifest['index.html']

    expect(entry?.isEntry).toBe(true)
    const vendorEntries = manifestEntriesByName(manifest, 'vendor')
    expect(vendorEntries).toHaveLength(1)
    const vendorEntryPair = vendorEntries[0]
    if (!vendorEntryPair) throw new Error('vendor manifest entry missing')
    const [vendorKey, vendorEntry] = vendorEntryPair
    expect((entry?.imports ?? []).filter(id => manifest[id]?.name === 'vendor')).toEqual([vendorKey])

    const preloads = modulePreloads(html)
    expect(preloads).toEqual([dashboardHrefForManifestEntry(vendorEntry)])
    // The server puts the meta of its style nonce before the one end of the head
    // (Server_account_console.with_nonce_meta); without it, artifact previews get no sheet.
    expect(html.split('</head>')).toHaveLength(2)

    const outputs = (Array.isArray(buildResult) ? buildResult : [buildResult]) as Rollup.RollupOutput[]
    const chunks = outputs.flatMap(output => output.output)
      .filter((item): item is Rollup.OutputChunk => item.type === 'chunk')
    // The JS carries the identity it was built from as its GraphQL client
    // version (src/core/graphql-client.ts).
    expect(chunks.some(chunk => chunk.code.includes(JSON.stringify(identity.source_identity)))).toBe(true)
    const entryChunk = chunks.find(chunk => chunk.isEntry && chunk.facadeModuleId?.endsWith('/index.html'))
    if (!entryChunk) throw new Error('dashboard entry chunk missing')
    const sizes = new Map(chunks.map(chunk => [chunk.fileName, gzipSync(chunk.code).byteLength]))
    const report = (name: string, ...modules: string[]) => {
      const roots = modules.map(suffix => {
        const owner = chunks.find(chunk => chunk.moduleIds.some(id => id.endsWith('/src/workspaces/' + suffix)))
        if (!owner) throw new Error('not in bundle: ' + suffix)
        return owner
      })
      const closure = new Set([entryChunk, ...roots].flatMap(chunk => staticChunkClosure(chunks, chunk)))
      const gzipBytes = [...closure].reduce((sum, file) => {
        const bytes = sizes.get(file.fileName)
        if (bytes === undefined) throw new Error('no gzip data')
        return sum + bytes
      }, 0)
      process.stdout.write('CASEBOOK_BUNDLE ' + JSON.stringify({
        name, target, requests: closure.size, gzipBytes, totalChunks: chunks.length,
      }) + '\n')
    }
    report('shell')
    report('keepers', 'keepers/index.ts')
    report('chat', 'keepers/index.ts', 'keepers/keeper-chat-tab.ts')
    report('portrait', 'keepers/index.ts', 'keepers/keeper-portrait-candle-tab.ts')
    report('goals', 'work/index.ts', 'work/goals-tab.ts')
    report('lanes', 'lanes/workflows-tab.ts')
    for (const name of ['account', 'settings', 'models', 'knowledge', 'observability']) {
      report(name, name + '/index.ts')
    }
    report('memory', 'keepers/index.ts', 'keepers/keeper-memory-tab.ts')
    report('config', 'keepers/index.ts', 'keepers/keeper-config-tab.ts')
    const initialModuleIds = staticChunkClosure(chunks, entryChunk)
      .flatMap(chunk => Object.keys(chunk.modules))
      .map(moduleId => moduleId.replaceAll('\\', '/'))
    const allModuleIds = chunks
      .flatMap(chunk => Object.keys(chunk.modules))
      .map(moduleId => moduleId.replaceAll('\\', '/'))
    expect(allModuleIds.some(isValibotModule)).toBe(true)
    expect(initialModuleIds.some(isValibotModule)).toBe(false)
    expect(allModuleIds.some(isEffectModule)).toBe(false)

    // The persisted documents ship beside the bundle as Relay wrote them, and
    // the JS names its documents by the SHA-256 of those bytes, the bundle
    // hash the server computes from the file it serves
    // (src/core/graphql-document.ts).
    const shipped = readFileSync(join(outDir, 'persisted-documents.json'))
    expect(shipped.equals(readFileSync(resolve(__dirname, '__generated__/persisted-documents.json')))).toBe(true)
    const bundleHash = createHash('sha256').update(shipped).digest('hex')
    expect(chunks.some(chunk => chunk.code.includes(JSON.stringify(bundleHash)))).toBe(true)

    // Load only this build. The installed-product trial separately supplies
    // the HTTP service, operator workspace, fixtures and real data reads.
    const base = 'http://127.0.0.1/dashboard/'
    const files = new Map(outputs.flatMap(output => output.output)
      .map(file => [base + file.fileName, join(outDir, file.fileName)] as const))
    const context = await browser.newContext({ serviceWorkers: 'block' })
    try {
      await context.route('**/*', route => {
        const url = route.request().url()
        const path = files.get(url)
        if (path) return route.fulfill({ path })
        if (url === base) return route.fulfill({ contentType: 'text/html', body: html })
        return route.fulfill({ status: 401, json: {} })
      })
      const page = await context.newPage()
      const errors: string[] = []
      page.on('pageerror', error => errors.push(error.name + ' ' + error.message.slice(0, 130)))
      await page.goto(base, { waitUntil: 'domcontentloaded' })
      const modules = [entryChunk, ...['keepers/index.ts', 'keepers/keeper-portrait-candle-tab.ts', 'work/goals-tab.ts', 'lanes/workflows-tab.ts',
        'account/index.ts', 'settings/index.ts', 'models/index.ts', 'knowledge/index.ts', 'observability/index.ts',
        'keepers/keeper-memory-tab.ts', 'keepers/keeper-config-tab.ts'].map(suffix => {
        const chunk = chunks.find(c => c.moduleIds.some(id => id.endsWith('/src/workspaces/' + suffix)))
        if (!chunk) throw new Error('no module for ' + suffix)
        return chunk
      })]
      for (const chunk of modules) {
        try {
          await page.evaluate('import(' + JSON.stringify(base + chunk.fileName) + ').then(() => true)')
        } catch (error) {
          if (!(error instanceof Error)) throw error
          errors.push(chunk.name + ' ' + error.message.split('\n').slice(0, 3).join(' ').slice(0, 260))
        }
      }
      const shell = staticChunkClosure(chunks, entryChunk)
      const runtime = shell.find(c => c.name === 'vendor')
      if (!runtime) throw new Error('missing runtime')
      process.stdout.write('CASEBOOK_BOOT ' + JSON.stringify({
        target, errors: errors.slice(0, 2),
        imports: shell.slice(0, 6).map(c => [c.name, c.imports.slice(0, 10).map(f => chunks.find(s => s.fileName === f)?.name)]),
      }) + '\n')
      expect(staticChunkClosure(chunks, runtime).flatMap(c => c.imports)).not.toContain(runtime.fileName)
      expect(errors).toEqual([])
    } finally {
      await context.close()
    }
  }, 120_000)

  it('does not write a new stamp when bundle generation fails', async () => {
    const outDir = mkdtempSync(join(tmpdir(), 'masc-dashboard-failed-build-'))
    outDirs.push(outDir)

    // Fail after normal plugins have generated their assets, before Rollup
    // commits them to disk. A stamp written eagerly in a build hook would
    // survive this failure and falsely mark this unbuilt directory as ready.
    await expect(build({
      configFile: resolve(__dirname, '../vite.config.ts'),
      logLevel: 'silent',
      plugins: [{
        name: 'fixture-failed-bundle',
        enforce: 'post',
        generateBundle() {
          this.error('fixture refuses generated bundle')
        },
      }],
      build: {
        outDir,
        emptyOutDir: true,
        sourcemap: false,
      },
    })).rejects.toThrow('fixture refuses generated bundle')

    expect(existsSync(join(outDir, '.build-stamp'))).toBe(false)
    expect(existsSync(join(outDir, 'index.html'))).toBe(false)
  }, 120_000)
})
