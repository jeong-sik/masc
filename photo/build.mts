// Builds one page out of the dashboard's real shell and the design board, with a studio of its own behind it. Give the
// folder for it. Nothing of the dashboard is changed.
import { createHash } from 'node:crypto'
import { readFile, readdir, writeFile } from 'node:fs/promises'
import { createRequire } from 'node:module'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const dash = resolve(process.env.DASHBOARD ?? resolve(here, '../dashboard'))
const out = resolve(process.argv[2]!)
const from = createRequire(resolve(dash, 'package.json'))
const { build } = await import(from.resolve('vite'))
const tailwindcss = (await import(from.resolve('@tailwindcss/vite'))).default
const { dashboardRelayPlugin } = await import(resolve(dash, 'dev/relay-plugin.ts'))
const { remoteMcpPlugin } = await import(resolve(dash, 'dev/remote-mcp.ts'))
const { withoutSoundProgramPlugin } = await import(resolve(dash, 'dev/sound-program-plugin.ts'))

/** The page opens these screens only. What the shell loads for the others stays out. */
const SCREENS = /design-board|addons-tab|\/lanes(\/|$)|lanes\/index|\/work\/index|inbox-tab|fast-approval-strip|queue-context-overlay|quick-peek-drawer|shortcut-help-modal|command-palette/
const onlyTheseScreens = {
  name: 'only-these-screens',
  enforce: 'pre' as const,
  resolveDynamicImport(specifier: unknown) {
    return typeof specifier === 'string' && !SCREENS.test(specifier) ? '\0nothing' : null
  },
  load(id: string) { return id === '\0nothing' ? 'export default {}' : null },
}

/** Width and height of a WebP, from its first chunk. */
function sizeOf(bytes: Buffer) {
  const chunk = bytes.toString('latin1', 12, 16)
  if (chunk === 'VP8 ') return { width: bytes.readUInt16LE(26) & 0x3fff, height: bytes.readUInt16LE(28) & 0x3fff }
  if (chunk === 'VP8L') {
    const bits = bytes.readUInt32LE(21)
    return { width: (bits & 0x3fff) + 1, height: ((bits >> 14) & 0x3fff) + 1 }
  }
  return { width: bytes.readUIntLE(24, 3) + 1, height: bytes.readUIntLE(27, 3) + 1 }
}
const kept = (type: string, bytes: Buffer) => ({
  sha: createHash('sha256').update(bytes).digest('hex'), type, base64: bytes.toString('base64'),
})
const files: Record<string, unknown> = {
  // Any bytes will do for a release: what is looked at is that the very same ones are saved.
  release: { ...kept('application/x-tar', Buffer.from(Uint8Array.from({ length: 400_000 }, (_, at) => (at * 31 + (at >> 7)) & 255))), width: 1, height: 1 },
}
for (const name of (await readdir(resolve(here, 'pictures'))).sort()) {
  const bytes = await readFile(resolve(here, 'pictures', name))
  files[name.replace(/\.webp$/, '')] = { ...kept('image/webp', bytes), ...sizeOf(bytes) }
}
await writeFile(resolve(here, 'files.json'), JSON.stringify(files))

const result = await build({
  root: dash, configFile: false, envFile: false, publicDir: false, logLevel: 'warn',
  define: { __MASC_SOURCE_IDENTITY__: 'null', __MASC_DASHBOARD_BUNDLE_HASH__: 'null' },
  plugins: [onlyTheseScreens, dashboardRelayPlugin(), remoteMcpPlugin(), withoutSoundProgramPlugin(), tailwindcss()],
  resolve: { alias: {
    '/dashboard/assets/fonts': resolve(dash, 'public/assets/fonts'),
    '@dash': resolve(dash, 'src'),
    'react-dom/client': from.resolve('react-dom/client'),
  } },
  build: {
    write: false, cssCodeSplit: false, modulePreload: false, target: 'es2022', minify: false, assetsInlineLimit: () => true,
    rollupOptions: { input: resolve(here, 'entry.ts'), output: { format: 'iife', inlineDynamicImports: true } },
  },
})
const script = result.output.find((file: any) => file.type === 'chunk' && file.isEntry)
const style = result.output.find((file: any) => file.type === 'asset' && file.fileName.endsWith('.css'))
await writeFile(resolve(out, 'board.js'), script.code)
await writeFile(resolve(out, 'board.css'), style.source)
console.log('built', script.code.length, 'letters of script and', style.source.length, 'of style')
