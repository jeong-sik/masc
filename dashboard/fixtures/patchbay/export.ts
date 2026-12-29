import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { bundleExample } from '../bundle-example'
import { scenes, type Screens } from './screens'

async function capturePairs(directory: string) {
  const data: Screens = {}
  const png = async (name: string) => 'data:image/png;base64,' + await readFile(resolve(directory, name + '.png'), 'base64')
  for (const { shots } of scenes) {
    for (const { id } of shots) {
      data[id] = { desktop: await png('desktop-' + id), phone: await png('phone-' + id) }
    }
  }
  return `<script type="application/json" id="captures">${JSON.stringify(data)}</script>`
}

export async function writePatchbayExample(directory: string) {
  const { css, js } = await bundleExample(new URL('./preview.ts', import.meta.url))
  const page = (captures = '') => `<!doctype html>
<html lang="ko" data-theme="dark" data-accent="brass">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; connect-src 'none'; base-uri 'none'; form-action 'none'">
<title>Patchbay · 배선 체험</title>
<style>${css}</style>
</head>
<body>
<div id="example"><noscript>배선 체험을 열려면 브라우저에서 JavaScript를 켜세요.</noscript></div>
${captures}
<script>${js}</script>
</body>
</html>`
  await mkdir(directory, { recursive: true })
  const file = resolve(directory, 'patchbay.html')
  await writeFile(file, page())
  // The portable example can be built and exercised even if an unrelated
  // gallery journey failed to capture one of the screenshots.
  return {
    file,
    async writeComparison() {
      const comparison = resolve(directory, 'patchbay-themes.html')
      await writeFile(comparison, page(await capturePairs(directory)))
      return comparison
    },
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const directory = fileURLToPath(new URL('../../../artifacts/dashboard/patchbay/', import.meta.url))
  console.log((await writePatchbayExample(directory)).file)
}
