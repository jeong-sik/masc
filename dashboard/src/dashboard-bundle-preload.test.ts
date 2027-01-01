import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { runInNewContext } from 'node:vm'
import { build, type Rollup } from 'vite'
import { afterEach, describe, expect, it } from 'vitest'
import type * as MascCharts from './lib/artifact-masc-charts'

type ManifestEntry = {
  file?: string
  imports?: string[]
  isEntry?: boolean
  name?: string
}

const outDirs: string[] = []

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

// Run the classic script that this build ships. Public files and a
// plausible path from a different build must stay with the browser.
function workerFetch(outDir: string) {
  const origin = 'https://masc.example'
  const listeners = new Map<string, (event: unknown) => void>()
  const self = {
    location: { origin },
    addEventListener: (name: string, listener: (event: unknown) => void) => listeners.set(name, listener),
  }
  const fetch = async (request: { url: string, mode: string }) => {
    if (request.mode === 'navigate') throw new TypeError('offline')
    return new Response(request.url)
  }
  runInNewContext(readFileSync(join(outDir, 'sw.js'), 'utf8'), { self, URL, Response, fetch })
  const handle = listeners.get('fetch')
  if (!handle) throw new Error('the built service worker did not register for fetches')
  return (name: string, mode: 'navigate' | 'same-origin' = 'same-origin') => {
    const url = new URL(name, origin).href
    let handled: Promise<Response> | undefined
    handle({
      request: { url, method: 'GET', mode },
      respondWith: (reply: Promise<Response>) => { handled = reply },
    })
    return handled
  }
}

// Exercise the page as returned by the worker, with no app modules or
// external scripts. A deadline is cancelled on every completed probe.
// Only an automatic reload should leave a timer behind.
async function exerciseReconnect(html: string, ready: object) {
  const page = new DOMParser().parseFromString(html, 'text/html')
  const scripts = page.querySelectorAll('script')
  expect(scripts).toHaveLength(1)
  const code = scripts[0]?.textContent
  if (!code || scripts[0]?.hasAttribute('src')) throw new Error('missing inline reconnect script')
  const timers = new Map<number, () => void>()
  const callbacks: { poll?: () => Promise<void>; online?: () => Promise<void> } = {}
  let next = 0
  let reloads = 0
  let firstDone!: () => void
  const initial = new Promise<void>(resolve => { firstDone = resolve })
  const window = {
    location: { reload: () => { reloads++ } },
    addEventListener(name: string, run: () => Promise<void>) { if (name === 'online') callbacks.online = run },
    setTimeout(run: () => void) { timers.set(++next, run); return next },
    clearTimeout(id: number) { timers.delete(id); firstDone() },
    setInterval(run: () => Promise<void>) { callbacks.poll = run },
  }
  const requests: Array<[string, RequestCache | undefined, RequestRedirect | undefined]> = []
  let reply = new Response(JSON.stringify({ ready: false }))
  const fetch = async (path: string, init: RequestInit) => {
    requests.push([path, init.cache, init.redirect])
    return reply
  }
  runInNewContext(code, { window, document: page, navigator: { onLine: true }, AbortController, fetch })
  expect(requests).toEqual([['/health/ready', 'no-store', 'error']])
  await initial
  expect(timers.size).toBe(0)
  if (!callbacks.poll || !callbacks.online) throw new Error('missing automatic recovery')
  for (const [status, body] of [
    [200, '<html>not ready</html>'],
    [200, { ready: 'true' }],
    [200, { ready: true, phase: 'blocking' }],
    [200, { ready: true, phase: 'ready', step: 'initializing' }],
    [202, { ready: true }],
    [503, { ready: true }],
    [503, { ready: false, phase: 'blocking' }],
  ] as const) {
    reply = new Response(typeof body === 'string' ? body : JSON.stringify(body), { status })
    const before = requests.length
    await callbacks.poll()
    expect(requests).toHaveLength(before + 1)
    expect(timers.size).toBe(0)
    expect(reloads).toBe(0)
  }
  reply = new Response(JSON.stringify(ready))
  await callbacks.online()
  const accepted = requests.length
  await callbacks.poll()
  expect(requests).toHaveLength(accepted)
  expect(timers.size).toBe(1)
  for (const run of timers.values()) run()
  expect(reloads).toBe(1)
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
  afterEach(() => {
    while (outDirs.length > 0) {
      const dir = outDirs.pop()
      if (dir) rmSync(dir, { recursive: true, force: true })
    }
  })

  it('keeps only the vendor runtime chunk in the initial preload list', async () => {
    const outDir = mkdtempSync(join(tmpdir(), 'masc-dashboard-preload-'))
    outDirs.push(outDir)

    // A direct Vite build used to erase the previous stamp while replacing
    // the HTML, leaving a working dashboard that /health called missing.
    writeFileSync(join(outDir, '.build-stamp'), 'previous-build\n')
    const startedAt = Date.now()
    const buildResult = await build({
      configFile: resolve(__dirname, '../vite.config.ts'),
      logLevel: 'silent',
      build: {
        outDir,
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
    // Keep the relative path visible to the test selector when only the probe changes.
    const probe = resolve(__dirname, '../../lib/build_commit/probe-commit.sh')
    const probeEnv = execFileSync('sh', [probe, '--print-env'], {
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
    const fromWorker = workerFetch(outDir)
    const built = outputs.flatMap(output => output.output)
      .filter(item => item.fileName.startsWith('assets/') && /\.(js|css|wasm)$/.test(item.fileName))
    expect(built.some(item => item.fileName === entryChunk.fileName)).toBe(true)
    const missed = []
    for (const { fileName } of built) {
      const response = await fromWorker('/dashboard/' + encodeURI(fileName))
      if (!response?.ok) missed.push(fileName)
    }
    expect(missed).toEqual([])
    expect(fromWorker('/dashboard/assets/not-emitted-AbC12345.js')).toBeUndefined()
    expect(fromWorker('/dashboard/assets/icons/icon-192.png')).toBeUndefined()
    const offline = await fromWorker('/dashboard/keepers', 'navigate')
    if (offline?.status !== 503) throw new Error('the worker did not provide an offline page')
    const recovery = await offline.text()
    for (const ready of [{ ready: true }, { ready: true, phase: 'ready' }, { ready: true, phase: 'degraded' }]) {
      await exerciseReconnect(recovery, ready)
    }
    // A runtime helper bundled with a React class can make vendor load that
    // class before React.Component exists. Check the emitted import graph.
    const runtime = chunks.find(chunk => chunk.fileName === vendorEntry.file)
    if (!runtime) throw new Error('vendor output chunk missing')
    const runtimeImports = staticChunkClosure(chunks, runtime).flatMap(chunk => chunk.imports)
    expect(runtimeImports).not.toContain(runtime.fileName)
    // Calling into a shared component should not load the Keeper roster and
    // chat on a direct visit to the account or model screen.
    const workspaceChunk = (name: string) => {
      const path = resolve(__dirname, 'workspaces', name, 'index.ts').replaceAll('\\', '/')
      const owner = chunks.find(chunk => chunk.moduleIds.includes(path))
      if (!owner) throw new Error(`Workspace output missing for ${name}`)
      return owner
    }
    const keeperEntry = workspaceChunk('keepers')
    for (const name of ['account', 'models']) {
      expect(staticChunkClosure(chunks, workspaceChunk(name)).includes(keeperEntry)).toBe(false)
    }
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

    // The server writes this script into a shared page, where nothing else of
    // the bundle can be loaded, so it has to draw by itself.
    const drawing = readFileSync(join(outDir, 'shared-charts.js'), 'utf8')
    const { enhanceMascChartFigures } = new Function(`${drawing}; return mascCharts`)() as typeof MascCharts
    const page = new DOMParser().parseFromString(
      '<figure data-masc-chart="column"><table><tr><th>달</th><th>수</th></tr><tr><td>1월</td><td>10</td></tr></table></figure>',
      'text/html')
    enhanceMascChartFigures(page)
    expect(page.querySelector('figure svg')?.textContent).toContain('1월')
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
