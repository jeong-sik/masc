import { execFileSync } from 'node:child_process'
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { afterEach, describe, expect, it } from 'vitest'
import {
  analyzeBundle,
  formatMarkdownReport,
  matchesChunkName,
  runBundleReport,
  SOFT_TARGETS,
} from '../scripts/check-bundle-budget.mjs'

const SCRIPT_PATH = resolve(dirname(fileURLToPath(import.meta.url)), '../scripts/check-bundle-budget.mjs')
const tempDirs = []

function makeTempDir(prefix) {
  const dir = mkdtempSync(join(tmpdir(), prefix))
  tempDirs.push(dir)
  return dir
}

function makeFixtureDist({
  appCoreBytes = 120_000,
  coreBytes = 80_000,
  keepersBytes = 110_000,
  keeperChatTabBytes = 95_000,
  vendorBytes = 200_000,
  bootCssBytes = 60_000,
  lazyExtraBytes = 320_000,
  tailwindResidue = false,
  cssCommentOnlyLayer = true,
  includeSecondBootCss = false,
} = {}) {
  const distDir = makeTempDir('masc-bundle-budget-')
  const assetsDir = join(distDir, 'assets')
  mkdirSync(assetsDir, { recursive: true })

  const padJs = (prefix, targetBytes) => {
    const padLen = Math.max(0, targetBytes - prefix.length)
    return `${prefix}${'a'.repeat(padLen)}`
  }
  const padCss = (prefix, targetBytes) => {
    const padLen = Math.max(0, targetBytes - prefix.length - 10)
    return `${prefix}.x{content:"${'b'.repeat(padLen)}"}`
  }

  writeFileSync(
    join(assetsDir, 'index-AbCd1234.js'),
    'import "./app-core-EfGh5678.js";\nimport "./core-IjKl9012.js";\nimport "./vendor-MnOp3456.js";\nconsole.log("boot");\n',
  )
  writeFileSync(
    join(assetsDir, 'app-core-EfGh5678.js'),
    padJs('import "./core-IjKl9012.js";\nexport const appCore = "', appCoreBytes - 2) + '";',
  )
  writeFileSync(
    join(assetsDir, 'core-IjKl9012.js'),
    padJs('import "./vendor-MnOp3456.js";\nexport const core = "', coreBytes - 2) + '";',
  )
  writeFileSync(
    join(assetsDir, 'vendor-MnOp3456.js'),
    padJs('export const vendor = "', vendorBytes - 2) + '";',
  )
  // Hyphenated Vite hash to verify chunk matcher handles `-` inside base64url hash.
  writeFileSync(
    join(assetsDir, 'keepers-QrSt789-.js'),
    padJs('export const keepers = "', keepersBytes - 2) + '";',
  )
  writeFileSync(
    join(assetsDir, 'keeper-chat-tab-UvWx123_.js'),
    padJs('export const chat = "', keeperChatTabBytes - 2) + '";',
  )
  writeFileSync(
    join(assetsDir, 'alphaTab-YzAb4567.js'),
    padJs('export const bigLazy = "', lazyExtraBytes - 2) + '";',
  )

  const cssHead = [
    cssCommentOnlyLayer ? '/* @layer utilities should be ignored inside comments */\n' : '',
    tailwindResidue ? '@layer utilities { .flex { display: flex; } }\n' : '',
  ].join('')
  writeFileSync(join(assetsDir, 'app-core-CssA1234.css'), padCss(cssHead, bootCssBytes))
  if (includeSecondBootCss) {
    writeFileSync(join(assetsDir, 'index-CssB5678.css'), '.boot-extra { color: red; }\n')
  }
  writeFileSync(join(assetsDir, 'lazy-panel-CssC9012.css'), '.lazy { display: block; }\n')

  const extraCssLink = includeSecondBootCss
    ? '  <link rel="stylesheet" crossorigin href="/dashboard/assets/index-CssB5678.css">\n'
    : ''
  writeFileSync(
    join(distDir, 'index.html'),
    [
      '<!DOCTYPE html>',
      '<html>',
      '<head>',
      '  <!-- <link rel="stylesheet" href="/dashboard/assets/commented-out.css"> -->',
      '  <script type="module" crossorigin src="/dashboard/assets/index-AbCd1234.js"></script>',
      '  <link rel="stylesheet" crossorigin href="/dashboard/assets/app-core-CssA1234.css">',
      extraCssLink.trimEnd(),
      '  <link crossorigin="" href="/dashboard/assets/vendor-MnOp3456.js" rel="modulepreload">',
      '</head>',
      '<body><div id="app"></div></body>',
      '</html>',
    ].filter(Boolean).join('\n'),
  )

  return distDir
}

function runCli(args, env = {}) {
  try {
    const stdout = execFileSync(process.execPath, [SCRIPT_PATH, ...args], {
      encoding: 'utf8',
      env: { ...process.env, GITHUB_STEP_SUMMARY: '', ...env },
      stdio: ['ignore', 'pipe', 'pipe'],
    })
    return { status: 0, stdout, stderr: '' }
  } catch (error) {
    return {
      status: error.status ?? 1,
      stdout: String(error.stdout ?? ''),
      stderr: String(error.stderr ?? ''),
    }
  }
}

describe('check-bundle-budget.mjs', () => {
  afterEach(() => {
    while (tempDirs.length > 0) {
      const dir = tempDirs.pop()
      if (dir) rmSync(dir, { recursive: true, force: true })
    }
  })

  it('matches Vite base64url chunk hashes including hyphens without cross-matching prefixes', () => {
    expect(matchesChunkName('keepers-QrSt789-.js', 'keepers')).toBe(true)
    expect(matchesChunkName('app-core-CnS8n7yP.js', 'app-core')).toBe(true)
    expect(matchesChunkName('keeper-chat-tab-Da5EfBiE.js', 'keeper-chat-tab')).toBe(true)
    expect(matchesChunkName('keeper-chat-tab-Da5EfBiE.js', 'keepers')).toBe(false)
    expect(matchesChunkName('keeper-shared-9-DSCWIac-.js', 'keepers')).toBe(false)
    expect(matchesChunkName('app-core-extra-CnS8n7yP.js', 'app-core')).toBe(false)
  })

  it('computes initial static JS closure, boot CSS, key chunks, lazy chunks, and Markdown/JSON formats', () => {
    const distDir = makeFixtureDist({ includeSecondBootCss: true })
    const report = analyzeBundle({ distDir })

    expect(report.softTargets.allWithinTargets).toBe(true)
    expect(report.softTargets.checks.every(c => c.status === 'ok')).toBe(true)
    expect(report.tailwindResidue.count).toBe(0)

    // Initial static JS closure must contain index, app-core, core, vendor (not keepers/chat/alphaTab).
    expect(report.initialJs.files.map(f => f.name).sort()).toEqual([
      'app-core-EfGh5678.js',
      'core-IjKl9012.js',
      'index-AbCd1234.js',
      'vendor-MnOp3456.js',
    ])
    expect(report.bootCss.files.map(f => f.name).sort()).toEqual([
      'app-core-CssA1234.css',
      'index-CssB5678.css',
    ])
    expect(report.largestLazyJs[0]?.name).toBe('alphaTab-YzAb4567.js')

    const md = formatMarkdownReport(report, { strict: false })
    expect(md).toContain('## Dashboard Bundle Telemetry')
    expect(md).toContain('Mode: `record-only`')
    expect(md).toContain('### Soft Reference Targets')
    expect(md).toContain('`app-core` JS (raw)')
    expect(md).toContain('`keepers` JS (raw)')
    expect(md).toContain('Boot `<link>` CSS total (raw)')
    expect(md).toContain('Tailwind `@layer utilities` residue')
    expect(md).toContain('Total Initial Static JS')
    expect(md).toContain('alphaTab-YzAb4567.js')

    const jsonRun = runBundleReport(['--dist', distDir, '--json'], {})
    expect(jsonRun.exitCode).toBe(0)
    const parsed = JSON.parse(jsonRun.output)
    expect(parsed.schema).toBe('masc.dashboard-bundle-report.v1')
    expect(parsed.mode).toBe('record-only')
    expect(parsed.softTargets.allWithinTargets).toBe(true)
    expect(parsed.keyChunks.find(c => c.chunk === 'keepers')?.files).toEqual(['assets/keepers-QrSt789-.js'])
  })

  it('exits 0 in default record-only mode on budget overrun and Tailwind residue, and exits 1 with --strict', () => {
    const distDir = makeFixtureDist({
      appCoreBytes: SOFT_TARGETS.appCoreMaxBytes + 15_000,
      keepersBytes: SOFT_TARGETS.keepersMaxBytes + 5_000,
      bootCssBytes: SOFT_TARGETS.bootCssMaxBytes + 10_000,
      tailwindResidue: true,
    })

    const recordOnly = runCli(['--dist', distDir])
    expect(recordOnly.status).toBe(0)
    expect(recordOnly.stdout).toContain('OVER (soft)')
    expect(recordOnly.stdout).toContain('Tailwind `@layer utilities` residue')
    expect(recordOnly.stdout).toContain('assets/app-core-CssA1234.css')

    const recordOnlyJson = runCli(['--dist', distDir, '--json'])
    expect(recordOnlyJson.status).toBe(0)
    const parsed = JSON.parse(recordOnlyJson.stdout)
    expect(parsed.mode).toBe('record-only')
    expect(parsed.softTargets.allWithinTargets).toBe(false)
    expect(parsed.tailwindResidue.count).toBe(1)
    expect(parsed.softTargets.checks.every(c => c.status === 'over')).toBe(true)

    const strictRun = runCli(['--dist', distDir, '--strict'])
    expect(strictRun.status).toBe(1)
    expect(strictRun.stdout).toContain('Mode: `strict`')
    expect(strictRun.stdout).toContain('OVER (soft)')
  })

  it('appends the Markdown report to GITHUB_STEP_SUMMARY when configured', () => {
    const distDir = makeFixtureDist()
    const summaryDir = makeTempDir('masc-gh-summary-')
    const summaryFile = join(summaryDir, 'step-summary.md')
    writeFileSync(summaryFile, '# Prior Step\n\n')

    const res = runCli(['--dist', distDir, '--json'], { GITHUB_STEP_SUMMARY: summaryFile })
    expect(res.status).toBe(0)
    expect(() => JSON.parse(res.stdout)).not.toThrow()

    const summaryText = readFileSync(summaryFile, 'utf8')
    expect(summaryText).toContain('# Prior Step')
    expect(summaryText).toContain('## Dashboard Bundle Telemetry')
    expect(summaryText).toContain('### Soft Reference Targets')
    expect(summaryText).toContain('Total Boot CSS')
  })

  it('fails with a clear stderr message when the build directory or index.html is missing', () => {
    const missingDir = join(makeTempDir('masc-missing-dist-'), 'does-not-exist')
    const missingRes = runCli(['--dist', missingDir])
    expect(missingRes.status).toBe(1)
    expect(missingRes.stderr).toContain('Dashboard build directory not found')
    expect(missingRes.stderr).toContain('vite build')

    const emptyDir = makeTempDir('masc-empty-dist-')
    const noHtmlRes = runCli(['--dist', emptyDir])
    expect(noHtmlRes.status).toBe(1)
    expect(noHtmlRes.stderr).toContain('index.html not found')
  })
})
