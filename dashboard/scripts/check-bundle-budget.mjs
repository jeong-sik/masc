// Record-only bundle telemetry reporter for the built MASC dashboard.
//
// Reads the built output directory (default: ../assets/dashboard) and measures:
// - Key JS chunks (app-core, core, keepers, keeper-chat-tab, vendor)
// - Initial static JS closure reachable from index.html (<script type="module">
//   and <link rel="modulepreload"> plus transitive static ES imports)
// - Largest lazy JS chunks
// - Boot <link rel="stylesheet"> CSS and total emitted CSS
// - Tailwind `@layer utilities` residue across emitted stylesheets
// - Soft reference targets (record-only by default: exits 0; pass --strict to exit 1)

import { appendFileSync, existsSync, readdirSync, readFileSync, realpathSync, statSync } from 'node:fs'
import { basename, dirname, relative, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'
import { parseArgs } from 'node:util'
import { gzipSync } from 'node:zlib'
import ts from 'typescript'

const DEFAULT_BASE_PATH = '/dashboard/'
const DEFAULT_TOP_LAZY = 10
const BYTES_PER_KB = 1000

export const SOFT_TARGETS = Object.freeze({
  appCoreMaxBytes: 250 * BYTES_PER_KB,
  keepersMaxBytes: 250 * BYTES_PER_KB,
  bootCssMaxBytes: 200 * BYTES_PER_KB,
  tailwindUtilityLayersMax: 0,
})

export const KEY_JS_CHUNKS = Object.freeze([
  'app-core',
  'core',
  'keepers',
  'keeper-chat-tab',
  'vendor',
])

const HTML_COMMENT_RE = /<!--[\s\S]*?-->/g
const HTML_TAG_RE = /<(script|link)\b([^>]*?)>/gi
const HTML_ATTR_RE = /([a-zA-Z_:][-a-zA-Z0-9_:.]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g
const CSS_COMMENT_RE = /\/\*[\s\S]*?\*\//g
const TAILWIND_LAYER_UTILITIES_RE = /@layer\s+utilities\b/gi
const VITE_HASH_RE = /^[A-Za-z0-9_-]{8}$/
const SIMPLE_HASH_RE = /^[A-Za-z0-9_]+$/

export function defaultDistDir() {
  return resolve(dirname(fileURLToPath(import.meta.url)), '..', '..', 'assets', 'dashboard')
}

export function formatKb(bytes) {
  return `${(bytes / BYTES_PER_KB).toFixed(2)} kB`
}

function toPosixRelative(rootDir, fullPath) {
  return relative(rootDir, fullPath).split(sep).join('/')
}

function isInsideDir(rootDir, targetPath) {
  const rel = relative(rootDir, targetPath)
  return rel !== '' && !rel.startsWith('..') && !rel.startsWith(`..${sep}`)
}

function measureFile(filePath, distDir) {
  const content = readFileSync(filePath)
  return {
    file: toPosixRelative(distDir, filePath),
    name: basename(filePath),
    rawBytes: content.length,
    gzipBytes: gzipSync(content).length,
    content,
  }
}

function sumSizes(files) {
  let rawBytes = 0
  let gzipBytes = 0
  for (const file of files) {
    rawBytes += file.rawBytes
    gzipBytes += file.gzipBytes
  }
  return { rawBytes, gzipBytes }
}

function parseAttributes(rawAttrs) {
  const attrs = new Map()
  for (const match of rawAttrs.matchAll(HTML_ATTR_RE)) {
    const key = match[1].toLowerCase()
    const value = match[2] ?? match[3] ?? match[4] ?? ''
    attrs.set(key, value)
  }
  return attrs
}

function resolveDashboardHref(href, distDir, basePath = DEFAULT_BASE_PATH) {
  if (!href || /^(?:https?:|data:|blob:|\/\/)/i.test(href)) return null
  const cleanHref = href.split(/[?#]/, 1)[0]
  let relPath = cleanHref
  if (relPath.startsWith(basePath)) {
    relPath = relPath.slice(basePath.length)
  } else if (relPath.startsWith('/')) {
    relPath = relPath.slice(1)
  }
  const fullPath = resolve(distDir, relPath)
  if (!isInsideDir(distDir, fullPath)) return null
  return fullPath
}

export function parseIndexHtmlReferences(html, distDir) {
  const stripped = html.replace(HTML_COMMENT_RE, '')
  const entryScripts = []
  const modulePreloads = []
  const stylesheets = []

  for (const match of stripped.matchAll(HTML_TAG_RE)) {
    const tag = match[1].toLowerCase()
    const attrs = parseAttributes(match[2] ?? '')
    if (tag === 'script') {
      const type = (attrs.get('type') ?? '').toLowerCase()
      const src = attrs.get('src')
      if (type === 'module' && src) {
        const resolved = resolveDashboardHref(src, distDir)
        if (resolved) entryScripts.push({ href: src, fullPath: resolved })
      }
      continue
    }
    if (tag === 'link') {
      const relTokens = (attrs.get('rel') ?? '').toLowerCase().split(/\s+/).filter(Boolean)
      const href = attrs.get('href')
      if (!href) continue
      const resolved = resolveDashboardHref(href, distDir)
      if (!resolved) continue
      if (relTokens.includes('modulepreload')) {
        modulePreloads.push({ href, fullPath: resolved })
      } else if (relTokens.includes('stylesheet')) {
        stylesheets.push({ href, fullPath: resolved })
      }
    }
  }

  return { entryScripts, modulePreloads, stylesheets }
}

function extractStaticJsImports(filePath, code) {
  const sf = ts.createSourceFile(filePath, code, ts.ScriptTarget.Latest, false, ts.ScriptKind.JS)
  const specifiers = []
  for (const stmt of sf.statements) {
    if (
      (ts.isImportDeclaration(stmt) || ts.isExportDeclaration(stmt))
      && stmt.moduleSpecifier
      && ts.isStringLiteral(stmt.moduleSpecifier)
    ) {
      specifiers.push(stmt.moduleSpecifier.text)
    }
  }
  return specifiers
}

function resolveImportTarget(fromFile, specifier, distDir) {
  if (specifier.startsWith('./') || specifier.startsWith('../')) {
    const target = resolve(dirname(fromFile), specifier)
    return isInsideDir(distDir, target) ? target : null
  }
  if (specifier.startsWith('/')) {
    return resolveDashboardHref(specifier, distDir)
  }
  return null
}

/**
 * Matches a built JS filename against a logical Rollup/Vite chunk name while
 * tolerating hyphens inside Vite's 8-char base64url hashes (e.g. `DSCWIac-`)
 * without confusing `keepers-*` with `keeper-chat-tab-*`.
 */
export function matchesChunkName(fileName, chunkName) {
  if (fileName === `${chunkName}.js`) return true
  const prefix = `${chunkName}-`
  if (!fileName.startsWith(prefix) || !fileName.endsWith('.js')) return false
  const hashPart = fileName.slice(prefix.length, -'.js'.length)
  return VITE_HASH_RE.test(hashPart) || SIMPLE_HASH_RE.test(hashPart)
}

function countTailwindUtilityLayers(cssText) {
  const uncommented = cssText.replace(CSS_COMMENT_RE, '')
  const matches = uncommented.match(TAILWIND_LAYER_UTILITIES_RE)
  return matches ? matches.length : 0
}

function listAssetFiles(assetsDir) {
  const entries = readdirSync(assetsDir, { recursive: true, withFileTypes: true })
  return entries
    .filter(entry => entry.isFile())
    .map(entry => resolve(entry.parentPath, entry.name))
    .sort()
}

export function analyzeBundle(options = {}) {
  const distDir = resolve(options.distDir ?? defaultDistDir())
  const topLazyCount = options.topLazyCount ?? DEFAULT_TOP_LAZY
  const targets = { ...SOFT_TARGETS, ...(options.targets ?? {}) }

  if (!existsSync(distDir) || !statSync(distDir).isDirectory()) {
    throw new Error(`Dashboard build directory not found: ${distDir}. Run \`vite build\` first.`)
  }
  const indexHtmlPath = resolve(distDir, 'index.html')
  if (!existsSync(indexHtmlPath) || !statSync(indexHtmlPath).isFile()) {
    throw new Error(`Dashboard index.html not found in ${distDir}. Run \`vite build\` first.`)
  }
  const assetsDir = resolve(distDir, 'assets')
  if (!existsSync(assetsDir) || !statSync(assetsDir).isDirectory()) {
    throw new Error(`Dashboard assets directory not found: ${assetsDir}. Run \`vite build\` first.`)
  }

  const assetPaths = listAssetFiles(assetsDir)
  const measuredByPath = new Map()
  const jsFiles = []
  const cssFiles = []

  for (const fullPath of assetPaths) {
    if (fullPath.endsWith('.js')) {
      const m = measureFile(fullPath, distDir)
      measuredByPath.set(fullPath, m)
      jsFiles.push(m)
    } else if (fullPath.endsWith('.css')) {
      const m = measureFile(fullPath, distDir)
      measuredByPath.set(fullPath, m)
      cssFiles.push(m)
    }
  }

  const readOrMeasure = (fullPath, label) => {
    const cached = measuredByPath.get(fullPath)
    if (cached) return cached
    if (!existsSync(fullPath) || !statSync(fullPath).isFile()) {
      throw new Error(`Referenced ${label} asset not found on disk: ${toPosixRelative(distDir, fullPath)}`)
    }
    const measured = measureFile(fullPath, distDir)
    measuredByPath.set(fullPath, measured)
    return measured
  }

  const indexHtml = readFileSync(indexHtmlPath, 'utf8')
  const htmlRefs = parseIndexHtmlReferences(indexHtml, distDir)

  // Compute transitive initial static JS closure from index.html scripts + modulepreloads.
  const initialJsRoleByPath = new Map()
  const queue = []
  const enqueue = (fullPath, role) => {
    if (!initialJsRoleByPath.has(fullPath)) {
      initialJsRoleByPath.set(fullPath, role)
      queue.push(fullPath)
    }
  }
  for (const ref of htmlRefs.entryScripts) enqueue(ref.fullPath, 'entry')
  for (const ref of htmlRefs.modulePreloads) enqueue(ref.fullPath, 'modulepreload')

  while (queue.length > 0) {
    const currentPath = queue.shift()
    const current = readOrMeasure(currentPath, 'initial JS')
    const specifiers = extractStaticJsImports(currentPath, current.content.toString('utf8'))
    for (const specifier of specifiers) {
      const target = resolveImportTarget(currentPath, specifier, distDir)
      if (target && target.endsWith('.js')) {
        enqueue(target, 'static-import')
      }
    }
  }

  const initialJsFiles = [...initialJsRoleByPath.entries()]
    .map(([fullPath, role]) => {
      const m = readOrMeasure(fullPath, 'initial JS')
      return { file: m.file, name: m.name, role, rawBytes: m.rawBytes, gzipBytes: m.gzipBytes }
    })
    .sort((a, b) => b.rawBytes - a.rawBytes || a.file.localeCompare(b.file))
  const initialJsFileSet = new Set(initialJsFiles.map(f => f.file))
  const initialJsTotal = sumSizes(initialJsFiles)

  // Boot CSS from index.html <link rel="stylesheet">.
  const bootCssPaths = []
  const bootCssSeen = new Set()
  for (const ref of htmlRefs.stylesheets) {
    if (bootCssSeen.has(ref.fullPath)) continue
    bootCssSeen.add(ref.fullPath)
    bootCssPaths.push(ref.fullPath)
  }
  const bootCssFiles = bootCssPaths
    .map(fullPath => {
      const m = readOrMeasure(fullPath, 'boot CSS')
      return { file: m.file, name: m.name, rawBytes: m.rawBytes, gzipBytes: m.gzipBytes }
    })
    .sort((a, b) => b.rawBytes - a.rawBytes || a.file.localeCompare(b.file))
  const bootCssTotal = sumSizes(bootCssFiles)

  // Key JS chunks.
  const keyChunks = KEY_JS_CHUNKS.map(chunkName => {
    const matches = jsFiles
      .filter(f => matchesChunkName(f.name, chunkName))
      .sort((a, b) => b.rawBytes - a.rawBytes || a.file.localeCompare(b.file))
    if (matches.length === 0) {
      return { chunk: chunkName, found: false, files: [], rawBytes: 0, gzipBytes: 0, inInitialClosure: false }
    }
    const totals = sumSizes(matches)
    return {
      chunk: chunkName,
      found: true,
      files: matches.map(m => m.file),
      rawBytes: totals.rawBytes,
      gzipBytes: totals.gzipBytes,
      inInitialClosure: matches.some(m => initialJsFileSet.has(m.file)),
    }
  })

  // Largest lazy (non-initial) JS chunks.
  const lazyJsFiles = jsFiles
    .filter(f => !initialJsFileSet.has(f.file))
    .sort((a, b) => b.rawBytes - a.rawBytes || a.file.localeCompare(b.file))
  const largestLazyJs = lazyJsFiles
    .slice(0, Math.max(0, topLazyCount))
    .map(f => ({ file: f.file, name: f.name, rawBytes: f.rawBytes, gzipBytes: f.gzipBytes }))

  // Scan all emitted CSS (assets/ + any boot CSS) for Tailwind `@layer utilities` residue.
  const allCssScanned = new Map()
  for (const m of cssFiles) allCssScanned.set(m.file, m)
  for (const fullPath of bootCssPaths) {
    const m = readOrMeasure(fullPath, 'boot CSS')
    if (!allCssScanned.has(m.file)) allCssScanned.set(m.file, m)
  }
  const tailwindResidueFiles = []
  let tailwindResidueCount = 0
  for (const m of [...allCssScanned.values()].sort((a, b) => a.file.localeCompare(b.file))) {
    const count = countTailwindUtilityLayers(m.content.toString('utf8'))
    if (count > 0) {
      tailwindResidueCount += count
      tailwindResidueFiles.push({ file: m.file, count })
    }
  }

  const allJsTotal = sumSizes(jsFiles)
  const allCssList = [...allCssScanned.values()]
  const allCssTotal = sumSizes(allCssList)

  const chunkByName = new Map(keyChunks.map(c => [c.chunk, c]))
  const appCore = chunkByName.get('app-core')
  const keepers = chunkByName.get('keepers')

  const checks = [
    {
      id: 'app-core-js',
      label: '`app-core` JS (raw)',
      unit: 'bytes',
      actual: appCore?.found ? appCore.rawBytes : null,
      gzipBytes: appCore?.found ? appCore.gzipBytes : null,
      limit: targets.appCoreMaxBytes,
      status: !appCore?.found ? 'missing' : appCore.rawBytes <= targets.appCoreMaxBytes ? 'ok' : 'over',
    },
    {
      id: 'keepers-js',
      label: '`keepers` JS (raw)',
      unit: 'bytes',
      actual: keepers?.found ? keepers.rawBytes : null,
      gzipBytes: keepers?.found ? keepers.gzipBytes : null,
      limit: targets.keepersMaxBytes,
      status: !keepers?.found ? 'missing' : keepers.rawBytes <= targets.keepersMaxBytes ? 'ok' : 'over',
    },
    {
      id: 'boot-css',
      label: 'Boot `<link>` CSS total (raw)',
      unit: 'bytes',
      actual: bootCssTotal.rawBytes,
      gzipBytes: bootCssTotal.gzipBytes,
      limit: targets.bootCssMaxBytes,
      status: bootCssTotal.rawBytes <= targets.bootCssMaxBytes ? 'ok' : 'over',
    },
    {
      id: 'tailwind-utilities',
      label: 'Tailwind `@layer utilities` residue',
      unit: 'count',
      actual: tailwindResidueCount,
      gzipBytes: null,
      limit: targets.tailwindUtilityLayersMax,
      status: tailwindResidueCount <= targets.tailwindUtilityLayersMax ? 'ok' : 'over',
    },
  ]

  return {
    schema: 'masc.dashboard-bundle-report.v1',
    distDir,
    softTargets: {
      allWithinTargets: checks.every(check => check.status === 'ok'),
      checks,
    },
    keyChunks,
    initialJs: {
      count: initialJsFiles.length,
      files: initialJsFiles,
      total: initialJsTotal,
    },
    bootCss: {
      count: bootCssFiles.length,
      files: bootCssFiles,
      total: bootCssTotal,
    },
    largestLazyJs,
    allJs: {
      count: jsFiles.length,
      total: allJsTotal,
    },
    allCss: {
      count: allCssList.length,
      total: allCssTotal,
    },
    tailwindResidue: {
      count: tailwindResidueCount,
      files: tailwindResidueFiles,
    },
  }
}

function statusBadge(status) {
  switch (status) {
    case 'ok':
      return 'OK'
    case 'over':
      return 'OVER (soft)'
    case 'missing':
      return 'MISSING'
    default:
      return String(status)
  }
}

export function formatMarkdownReport(report, options = {}) {
  const strict = Boolean(options.strict)
  const modeLine = strict
    ? 'Mode: `strict` (`--strict` enabled; exits non-zero if any reference target is exceeded or missing)'
    : 'Mode: `record-only` (soft reference targets; always exits `0`)'

  const lines = [
    '## Dashboard Bundle Telemetry',
    '',
    modeLine,
    '',
    '### Soft Reference Targets',
    '',
    '| Metric | Actual | Gzip | Reference Target | Status |',
    '| --- | ---: | ---: | ---: | --- |',
  ]

  for (const check of report.softTargets.checks) {
    const actualCell = check.actual === null
      ? '—'
      : check.unit === 'bytes' ? formatKb(check.actual) : String(check.actual)
    const gzipCell = check.gzipBytes === null ? '—' : formatKb(check.gzipBytes)
    const limitCell = check.unit === 'bytes' ? `<= ${formatKb(check.limit)}` : `<= ${check.limit}`
    lines.push(`| ${check.label} | ${actualCell} | ${gzipCell} | ${limitCell} | ${statusBadge(check.status)} |`)
  }

  lines.push(
    '',
    '### Key JS Chunks',
    '',
    '| Chunk | File | Raw | Gzip | Initial Boot |',
    '| --- | --- | ---: | ---: | --- |',
  )
  for (const chunk of report.keyChunks) {
    if (!chunk.found) {
      lines.push(`| \`${chunk.chunk}\` | *(not emitted)* | — | — | no |`)
    } else {
      const filesCell = chunk.files.map(f => `\`${basename(f)}\``).join(', ')
      lines.push(
        `| \`${chunk.chunk}\` | ${filesCell} | ${formatKb(chunk.rawBytes)} | ${formatKb(chunk.gzipBytes)} | ${chunk.inInitialClosure ? 'yes' : 'no'} |`,
      )
    }
  }

  lines.push(
    '',
    `### Initial Static JS Closure (${report.initialJs.count} files)`,
    '',
    '| File | Role | Raw | Gzip |',
    '| --- | --- | ---: | ---: |',
  )
  for (const file of report.initialJs.files) {
    lines.push(`| \`${file.file}\` | ${file.role} | ${formatKb(file.rawBytes)} | ${formatKb(file.gzipBytes)} |`)
  }
  lines.push(
    `| **Total Initial Static JS** | — | **${formatKb(report.initialJs.total.rawBytes)}** | **${formatKb(report.initialJs.total.gzipBytes)}** |`,
  )

  lines.push(
    '',
    `### Boot Stylesheets (${report.bootCss.count} linked in \`index.html\`)`,
    '',
    '| File | Raw | Gzip |',
    '| --- | ---: | ---: |',
  )
  for (const file of report.bootCss.files) {
    lines.push(`| \`${file.file}\` | ${formatKb(file.rawBytes)} | ${formatKb(file.gzipBytes)} |`)
  }
  lines.push(
    `| **Total Boot CSS** | **${formatKb(report.bootCss.total.rawBytes)}** | **${formatKb(report.bootCss.total.gzipBytes)}** |`,
  )
  lines.push(
    '',
    `Total emitted assets: ${report.allJs.count} JS (${formatKb(report.allJs.total.rawBytes)} raw / ${formatKb(report.allJs.total.gzipBytes)} gzip), ${report.allCss.count} CSS (${formatKb(report.allCss.total.rawBytes)} raw / ${formatKb(report.allCss.total.gzipBytes)} gzip).`,
  )

  if (report.largestLazyJs.length > 0) {
    lines.push(
      '',
      `### Largest Lazy JS Chunks (Top ${report.largestLazyJs.length})`,
      '',
      '| File | Raw | Gzip |',
      '| --- | ---: | ---: |',
    )
    for (const file of report.largestLazyJs) {
      lines.push(`| \`${file.file}\` | ${formatKb(file.rawBytes)} | ${formatKb(file.gzipBytes)} |`)
    }
  }

  if (report.tailwindResidue.count > 0) {
    lines.push(
      '',
      '### Tailwind `@layer utilities` Residue Details',
      '',
      ...report.tailwindResidue.files.map(item => `- \`${item.file}\`: ${item.count} occurrence(s)`),
    )
  }

  return `${lines.join('\n')}\n`
}

export function runBundleReport(argv = process.argv.slice(2), env = process.env) {
  const { values } = parseArgs({
    args: argv,
    options: {
      dist: { type: 'string' },
      json: { type: 'boolean', default: false },
      strict: { type: 'boolean', default: false },
      top: { type: 'string' },
    },
    strict: true,
  })

  let topLazyCount = DEFAULT_TOP_LAZY
  if (values.top !== undefined) {
    const parsed = Number(values.top)
    if (!Number.isInteger(parsed) || parsed < 0) {
      throw new Error(`Invalid --top value: ${values.top} (expected non-negative integer)`)
    }
    topLazyCount = parsed
  }

  const report = analyzeBundle({
    distDir: values.dist,
    topLazyCount,
  })
  const strict = Boolean(values.strict)
  const markdown = formatMarkdownReport(report, { strict })

  const summaryPath = env.GITHUB_STEP_SUMMARY?.trim()
  if (summaryPath) {
    appendFileSync(summaryPath, `${markdown}\n`, 'utf8')
  }

  const output = values.json
    ? `${JSON.stringify({ ...report, mode: strict ? 'strict' : 'record-only' }, null, 2)}\n`
    : markdown
  const exitCode = strict && !report.softTargets.allWithinTargets ? 1 : 0
  return { exitCode, output, markdown, report }
}

function isDirectCliInvocation() {
  const entry = process.argv[1]
  if (!entry) return false
  try {
    return realpathSync(fileURLToPath(import.meta.url)) === realpathSync(resolve(entry))
  } catch {
    return fileURLToPath(import.meta.url) === resolve(entry)
  }
}

if (isDirectCliInvocation()) {
  try {
    const { exitCode, output } = runBundleReport()
    process.stdout.write(output)
    process.exit(exitCode)
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error)
    process.stderr.write(`check-bundle-budget: ${message}\n`)
    process.exit(1)
  }
}
