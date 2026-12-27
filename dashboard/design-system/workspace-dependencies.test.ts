import { relative, resolve, sep } from 'node:path'
import ts from 'typescript'
import { expect, it } from 'vitest'

// Follow the real imports, including types, re-exports and lazy chunks. The
// application shell can register Workflows, but opening either of these
// workspaces must not require its code (even through a shared library).
it('keeps Keepers and Runtime usable independently of the Lanes workspace', () => {
  const root = resolve('src/workspaces')
  const entries = ['keepers/index.ts', 'runtime/index.ts'].map(file => resolve(root, file))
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
