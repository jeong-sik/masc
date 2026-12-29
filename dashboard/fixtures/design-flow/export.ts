/** From dashboard, run pnpm exec tsx fixtures/design-flow/export.ts.
 * Build the example alone, with no deployment configuration or .env files. */
import { mkdir, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { bundleExample } from '../bundle-example'

const here = fileURLToPath(new URL('.', import.meta.url))
const root = resolve(here, '../..')

export async function writeFlowExample(directory: string) {
  const { css, js } = await bundleExample(new URL('./preview.ts', import.meta.url))
  const page = `<!doctype html>
<html lang="ko" data-theme="light"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-src 'self' about:; img-src data: blob:; base-uri 'none'; form-action 'none'">
<title>WKBL 경기 결과 공유 · Design Studio 예제</title>
<style>
* { box-sizing:border-box }
body { margin:0; height:100dvh; display:grid; grid-template-rows:auto minmax(0,1fr); font:15px/1.5 system-ui,sans-serif }
button, input, select, textarea { font:inherit; color:inherit; background:none; border:0; margin:0 }
.demo { padding:10px 16px; display:flex; align-items:center; flex-wrap:wrap; gap:2px 16px; background:#0d243e; color:#f8faff; font-size:14px }
.demo b { color:#a2efd4 }
.demo small { font-size:13px; color:#d7e4f0 }
${css}
</style></head><body>
<div class="demo"><b>WKBL · 예제</b><span>저장한 동작에서 ‘쿼터 점수까지 공유’ 또는 ‘복사 권한이 없을 때’를 골라 재생하세요.</span>
<small>실제 복사나 Keeper 전송은 하지 않습니다.</small></div>
<main id="example" class="db-room"></main>
<script>${js}</script></body></html>`
  await mkdir(directory, { recursive: true })
  const file = resolve(directory, 'wkbl-flow.html')
  await writeFile(file, page)
  return file
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  await writeFlowExample(resolve(root, '../artifacts/dashboard/design-flow'))
}
