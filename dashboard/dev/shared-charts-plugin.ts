import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { transformWithEsbuild, type Plugin } from 'vite'

const SOURCE = fileURLToPath(new URL('../src/lib/artifact-masc-charts.ts', import.meta.url))
// The deployed asset name is the server's Server_shared_chart_page.charts_file.
export const SHARED_CHARTS_FILE = 'shared-charts.js'

/**
 * The chart drawing of the preview as one plain script that gives `mascCharts`.
 * The server writes it into a shared page, which loads nothing by address, so
 * it cannot be one of the modules that import each other. The source imports
 * nothing, and the document renderer image builds the same script from it.
 */
export async function sharedChartsScript(): Promise<string> {
  const { code } = await transformWithEsbuild(readFileSync(SOURCE, 'utf8'), SOURCE, {
    format: 'iife',
    globalName: 'mascCharts',
    minify: true,
    sourcemap: false,
  })
  return code
}

/** Ships {@link sharedChartsScript} beside the bundle. */
export function sharedChartsPlugin(): Plugin {
  return {
    name: 'masc-dashboard-shared-charts',
    apply: 'build',
    async generateBundle() {
      this.emitFile({ type: 'asset', fileName: SHARED_CHARTS_FILE, source: await sharedChartsScript() })
    },
  }
}
