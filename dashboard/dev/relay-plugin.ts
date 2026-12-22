import { dirname, relative, resolve, sep } from 'node:path'
import { Kind } from 'graphql/language/kinds.js'
import { parse } from 'graphql/language/parser.js'
import { Source } from 'graphql/language/source.js'
import ts from 'typescript'
import type { Plugin } from 'vite'
import project from '../package.json' with { type: 'json' }

const RELAY_PACKAGES = new Set(['react-relay', 'relay-runtime'])

function normalizePosix(filePath: string): string {
  return filePath.split(sep).join('/').replace(/\\/g, '/')
}

function toRelativeImport(fromFile: string, toFile: string): string {
  const rel = normalizePosix(relative(dirname(fromFile), toFile))
  return rel.startsWith('.') ? rel : `./${rel}`
}

function relayImports(source: ts.SourceFile) {
  const imports = new Map<string, ts.ImportSpecifier>()
  for (const node of source.statements) {
    if (!ts.isImportDeclaration(node) || node.importClause?.isTypeOnly
      || !ts.isStringLiteral(node.moduleSpecifier) || !RELAY_PACKAGES.has(node.moduleSpecifier.text)) continue
    const named = node.importClause?.namedBindings
    if (!named || !ts.isNamedImports(named)) continue
    for (const spec of named.elements) {
      if (!spec.isTypeOnly && (spec.propertyName ?? spec.name).text === 'graphql') {
        imports.set(spec.name.text, spec)
      }
    }
  }
  return imports
}

// Only local binding matters. The import declaration and its uses can be
// resolved without loading any other file in the application.
function localSymbols(source: ts.SourceFile) {
  const options: ts.CompilerOptions = {
    target: ts.ScriptTarget.Latest, module: ts.ModuleKind.ESNext,
    noLib: true, noResolve: true, types: [],
  }
  const host = ts.createCompilerHost(options)
  host.getSourceFile = file => file === source.fileName ? source : undefined
  return ts.createProgram([source.fileName], options, host).getTypeChecker()
}

function definitionName(node: ts.TemplateLiteral, id: string): string {
  if (!ts.isNoSubstitutionTemplateLiteral(node)) {
    throw new Error(`Relay graphql template in ${id} must not contain interpolations.`)
  }
  const { definitions } = parse(new Source(node.rawText ?? node.text, id), { noLocation: true })
  const definition = definitions[0]
  if (definitions.length !== 1 || !definition
    || (definition.kind !== Kind.OPERATION_DEFINITION && definition.kind !== Kind.FRAGMENT_DEFINITION)
    || !definition.name) {
    throw new Error(`Expected a single named GraphQL operation or fragment in ${id}.`)
  }
  return definition.name.value
}

/** Resolve imported tags and replace each with its compiler artifact. */
export function transformRelayGraphql(
  code: string,
  id: string,
  artifactDir: string,
): { code: string; map: null } | undefined {
  if (!code.includes('`') || !code.includes('import')) return undefined
  // An escaped import name can omit the literal spelling of graphql.
  // Let TypeScript decode the module names in that case.
  if (!code.includes('graphql') &&
    (!code.includes('\\') || !ts.preProcessFile(code).importedFiles.some(file => RELAY_PACKAGES.has(file.fileName)))) {
    return undefined
  }
  const source = ts.createSourceFile(id, code, ts.ScriptTarget.Latest)
  const tags = relayImports(source)
  if (!tags.size) return undefined

  const identifiers = new Set<string>()
  const uses: Array<{ node: ts.TaggedTemplateExpression; binding: ts.ImportSpecifier }> = []
  let needsBinding = false
  function visit(node: ts.Node) {
    if (ts.isIdentifier(node)) {
      const name = node.text
      if (name.startsWith('__mascRelay_')) identifiers.add(name)
      const tag = tags.get(name)
      // A shadowing declaration needs an identifier outside tag position.
      // Only the TypeScript binder decides whether such a name shadows a use.
      if (tag && node !== tag.name && node !== tag.propertyName) needsBinding = true
      return
    }
    if (ts.isTaggedTemplateExpression(node) && ts.isIdentifier(node.tag)) {
      const binding = tags.get(node.tag.text)
      if (binding) {
        uses.push({ node, binding })
        node.typeArguments?.forEach(visit)
        visit(node.template)
        return
      }
    }
    ts.forEachChild(node, visit)
  }
  visit(source)
  if (!uses.length) return undefined
  const checker = needsBinding ? localSymbols(source) : null
  const imports: string[] = []
  const parts: string[] = []
  let offset = 0
  let counter = 0
  for (const { node, binding } of uses) {
    if (checker && !checker.getSymbolAtLocation(node.tag)?.declarations?.includes(binding)) continue
    const name = definitionName(node.template, id)
    let ident: string
    do { ident = `__mascRelay_${name}_${counter++}` } while (identifiers.has(ident))
    const path = toRelativeImport(id, resolve(artifactDir, `${name}.graphql.ts`))
    imports.push(`import ${ident} from ${JSON.stringify(path)};`)
    parts.push(code.slice(offset, node.getStart(source)), ident)
    offset = node.end
  }
  if (!imports.length) return undefined
  parts.push(code.slice(offset))
  return { code: `${imports.join('\n')}\n${parts.join('')}`, map: null }
}

export function dashboardRelayPlugin(): Plugin {
  let srcDir = ''
  let artifactDir = ''
  let artifactPrefix = ''
  return {
    name: 'masc-dashboard-relay',
    enforce: 'pre',
    configResolved(config) {
      srcDir = normalizePosix(resolve(config.root, project.relay.src)) + '/'
      artifactDir = resolve(config.root, project.relay.artifactDirectory)
      artifactPrefix = normalizePosix(artifactDir) + '/'
    },
    transform(code, id) {
      const cleanId = id.split('?')[0]
      if (!cleanId) return undefined
      const normalized = normalizePosix(resolve(cleanId))
      if (!normalized.startsWith(srcDir)) return undefined
      if (!normalized.endsWith('.ts') && !normalized.endsWith('.tsx')) return undefined
      if (normalized.startsWith(artifactPrefix)) return undefined
      return transformRelayGraphql(code, resolve(cleanId), artifactDir)
    },
  }
}
