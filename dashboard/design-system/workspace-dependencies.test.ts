import { relative, resolve, sep } from 'node:path'
import ts from 'typescript'
import { expect, it } from 'vitest'

// Follow the real imports, including types, re-exports and lazy chunks. The
// application shell can register Workflows. Keep its workspace out of
// Keepers, Runtime and the shared Patchbay modules, including their tests.
it('keeps Keepers, Runtime and shared Patchbay independent of the Lanes workspace', () => {
  const root = resolve('src/workspaces')
  const entries = [
    resolve(root, 'keepers/index.ts'),
    resolve(root, 'runtime/index.ts'),
    ...ts.sys.readDirectory(resolve('src/patchbay'), ['.ts', '.tsx']),
    ...ts.sys.readDirectory(resolve('src/components/patchbay'), ['.ts', '.tsx']),
  ]
  const program = ts.createProgram(entries, {
    module: ts.ModuleKind.ESNext,
    moduleResolution: ts.ModuleResolutionKind.Bundler,
    types: [],
    noLib: true,
  })
  for (const file of entries) expect(program.getSourceFile(file), file).toBeDefined()
  const modules = program.getSourceFiles().map(file => relative(root, file.fileName).split(sep).join('/'))
  expect(modules.filter(file => file.startsWith('lanes/'))).toEqual([])
})
