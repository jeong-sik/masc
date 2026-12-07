import { dirname, relative, resolve, sep } from 'node:path'
import ts from 'typescript'
import type { Plugin } from 'vite'

const RELAY_PACKAGES = new Set(['react-relay', 'relay-runtime'])
const DEFINITION_RE = /\b(?:query|mutation|subscription|fragment)\s+([A-Za-z_][A-Za-z0-9_]*)\b/

function toRelativeImport(fromFile: string, toFile: string): string {
  const rel = relative(dirname(fromFile), toFile).split(sep).join('/')
  return rel.startsWith('.') ? rel : `./${rel}`
}

/**
 * Replaces `graphql\`...\`` tagged template literals with static imports of
 * Relay compiler's generated TypeScript artifacts in `src/__generated__/`.
 *
 * Uses the TypeScript AST directly (no Babel toolchain required) because the
 * dashboard writes zero JSX and builds with `htm` + Vite.
 */
export function transformRelayGraphql(
  code: string,
  id: string,
  artifactDir: string,
): { code: string; map: null } | undefined {
  if (!code.includes('graphql`')) return undefined

  const source = ts.createSourceFile(
    id,
    code,
    ts.ScriptTarget.Latest,
    true,
    id.endsWith('.tsx') || id.endsWith('.jsx') ? ts.ScriptKind.TSX : ts.ScriptKind.TS,
  )

  const graphqlTags = new Set<string>()
  const localBindings = new Set<string>()

  function collectImports(node: ts.Node) {
    if (
      ts.isImportDeclaration(node)
      && ts.isStringLiteral(node.moduleSpecifier)
      && RELAY_PACKAGES.has(node.moduleSpecifier.text)
    ) {
      const named = node.importClause?.namedBindings
      if (named && ts.isNamedImports(named)) {
        for (const spec of named.elements) {
          if ((spec.propertyName?.text ?? spec.name.text) === 'graphql') {
            graphqlTags.add(spec.name.text)
          }
        }
      }
    }
    if (
      (ts.isVariableDeclaration(node) || ts.isParameter(node) || ts.isBindingElement(node)
        || ts.isFunctionDeclaration(node) || ts.isClassDeclaration(node))
      && node.name
      && ts.isIdentifier(node.name)
    ) {
      localBindings.add(node.name.text)
    }
    ts.forEachChild(node, collectImports)
  }
  collectImports(source)

  const activeTags = new Set([...graphqlTags].filter((name) => !localBindings.has(name)))
  if (activeTags.size === 0) return undefined

  const edits: { start: number; end: number; text: string }[] = []
  const imports: string[] = []
  let counter = 0

  function visit(node: ts.Node) {
    if (
      ts.isTaggedTemplateExpression(node)
      && ts.isIdentifier(node.tag)
      && activeTags.has(node.tag.text)
    ) {
      if (!ts.isNoSubstitutionTemplateLiteral(node.template)) {
        throw new Error(`Relay graphql template in ${id} must not contain interpolations.`)
      }
      const match = DEFINITION_RE.exec(node.template.text)
      if (!match || !match[1]) {
        throw new Error(`Could not determine GraphQL operation or fragment name in ${id}.`)
      }
      const defName = match[1]
      const ident = `__mascRelay_${defName}_${counter++}`
      const target = resolve(artifactDir, `${defName}.graphql.ts`)
      const specifier = toRelativeImport(id, target)
      imports.push(`import ${ident} from ${JSON.stringify(specifier)};`)
      edits.push({
        start: node.getStart(source),
        end: node.end,
        text: ident,
      })
      return
    }
    ts.forEachChild(node, visit)
  }
  visit(source)

  if (edits.length === 0) return undefined

  const ordered = [...edits].sort((a, b) => b.start - a.start || b.end - a.end)
  let output = code
  for (const edit of ordered) {
    output = output.slice(0, edit.start) + edit.text + output.slice(edit.end)
  }
  return {
    code: `${imports.join('\n')}\n${output}`,
    map: null,
  }
}

export function dashboardRelayPlugin(): Plugin {
  let srcDir = ''
  let artifactDir = ''
  return {
    name: 'masc-dashboard-relay',
    enforce: 'pre',
    configResolved(config) {
      srcDir = resolve(config.root, 'src') + sep
      artifactDir = resolve(config.root, 'src/__generated__')
    },
    transform(code, id) {
      const cleanId = id.split('?')[0]
      if (!cleanId || !cleanId.startsWith(srcDir)) return undefined
      if (!cleanId.endsWith('.ts') && !cleanId.endsWith('.tsx')) return undefined
      if (cleanId.startsWith(artifactDir + sep)) return undefined
      return transformRelayGraphql(code, cleanId, artifactDir)
    },
  }
}
