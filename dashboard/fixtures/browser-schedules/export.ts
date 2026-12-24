// Bundle only the preview entry. Do not load the deployed dashboard, its
// .env files or the normal dashboard build (which writes to assets/).
import { mkdir, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { parseArgs } from 'node:util'
import tailwindcss from '@tailwindcss/vite'
import { build } from 'vite'
import { dashboardRelayPlugin } from '../../dev/relay-plugin'
import { readOnlyPreview } from './read-only'

const here = fileURLToPath(new URL('.', import.meta.url))
const root = resolve(here, '../..')
const directory = resolve(root, '../artifacts/dashboard/browser-schedules')
const { values } = parseArgs({ options: { dashboard: { type: 'string' }, check: { type: 'boolean' } } })

function dashboardLink(value: string | undefined): string {
  if (value === undefined) return ''
  const url = new URL(value)
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.search || url.hash) {
    throw new Error('Use the HTTP(S) dashboard base URL without credentials, query or fragment.')
  }
  return '<meta name="dashboard" content="' + url.href.replaceAll('&', '&amp;').replaceAll('"', '&quot;') + '">'
}
const link = dashboardLink(values.dashboard)
const result = await build({
  root, configFile: false, envFile: false, publicDir: false,
  // The dashboard build's constants. Without a bundle hash the page sends query text, not a document id.
  define: { __MASC_SOURCE_IDENTITY__: 'null', __MASC_DASHBOARD_BUNDLE_HASH__: 'null' },
  plugins: [dashboardRelayPlugin(), tailwindcss()],
  resolve: { alias: { '/dashboard/assets/fonts': resolve(root, 'public/assets/fonts') } },
  build: {
    write: false, cssCodeSplit: false, modulePreload: false, target: 'es2022',
    assetsInlineLimit: () => true,
    rollupOptions: {
      input: resolve(here, 'preview.ts'),
      output: { format: 'iife', inlineDynamicImports: true },
    },
  },
})
if (!('output' in result)) throw new Error('Expected one preview output.')
const script = result.output.find(file => file.type === 'chunk' && file.isEntry)
const style = result.output.find(file => file.type === 'asset' && file.fileName.endsWith('.css'))
if (script?.type !== 'chunk' || style?.type !== 'asset' || typeof style.source !== 'string') {
  throw new Error('The preview needs both the entry script and its stylesheet.')
}

const page = `<!doctype html>
<html lang="ko" data-theme="light" data-theme-preset="paper-sepia">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; form-action 'none'; base-uri 'none'">
${link}
<title>MASC · Add-ons와 예약 미리보기</title>
<style>${style.source.replace(/<\/style/gi, '<\\/style')}</style>
</head>
<body>
<div id="app">${readOnlyPreview()}</div>
<script>${script.code.replace(/<\/script/gi, '<\\/script')}</script>
</body>
</html>`
await mkdir(directory, { recursive: true })
const output = resolve(directory, 'index.html')
await writeFile(output, page)
console.log(output)

if (values.check) {
  const { checkPreview } = await import('./check')
  await checkPreview(output)
  console.log('Offline preview checks passed')
}
