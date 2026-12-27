import { dirname, relative, resolve, sep } from 'node:path'
import ts from 'typescript'
import { expect, it } from 'vitest'
import { FLOW_VIEW_IDS } from '../src/lib/flow-view-ids'

const src = resolve('src')
const local = (file: string) => relative(src, file).split(sep).join('/')
const drawing = (file: string) => FLOW_VIEW_IDS.find(id => file.startsWith(`flow-views/${id}/`))

// Use TypeScript's module resolution for value imports, type imports, re-exports
// and dynamic imports. Walk through shared library modules as well.
it('can load the drawing catalogue and stage without a host or a dependency between drawings', () => {
  const options: ts.CompilerOptions = { moduleResolution: ts.ModuleResolutionKind.Bundler, types: [], noLib: true }
  const host = ts.createCompilerHost(options)
  const violations: string[] = []
  host.resolveModuleNameLiterals = (names, owner) => names.map(({ text }) => {
    const result = ts.resolveModuleName(text, owner, options, host)
    const from = local(owner)
    if (!from.startsWith('flow-views/') && !from.startsWith('lib/')) return result
    if (result.resolvedModule?.isExternalLibraryImport) return result
    // Vite loads local CSS, fonts and image URLs itself.
    const file = result.resolvedModule?.resolvedFileName ?? (text.startsWith('.') ? resolve(dirname(owner), text) : null)
    if (file === null) return result
    const to = local(file)
    if (to.startsWith('lib/')) return result
    if (to.startsWith('assets/fonts/') && to.split('?')[0]?.endsWith('.woff2')) return result
    if (to.startsWith('assets/illustrations/') && to.endsWith('.svg?url&no-inline')) return result
    if (to.startsWith('flow-views/') && from.startsWith('flow-views/')) {
      const target = drawing(to)
      if (from === 'flow-views/catalogue.ts' || (to !== 'flow-views/catalogue.ts' && (!target || target === drawing(from)))) return result
    }
    violations.push(`${from} → ${to}`)
    return result
  })
  const program = ts.createProgram(['catalogue.ts', 'open-stage.ts'].map(name => resolve(src, 'flow-views', name)), options, host)
  for (const id of FLOW_VIEW_IDS) expect(program.getSourceFile(resolve(src, 'flow-views', id, 'index.ts')), id).toBeDefined()
  expect(violations).toEqual([])
})
