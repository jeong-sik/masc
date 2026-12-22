import { dirname, relative, resolve, sep } from 'node:path'
import ts from 'typescript'
import type { Plugin } from 'vite'
import project from '../package.json' with { type: 'json' }

const RELAY_PACKAGES = new Set(['react-relay', 'relay-runtime'])
const DEFINITION_RE = /^\s*(?:query|mutation|subscription|fragment)\s+([A-Za-z_][A-Za-z0-9_]*)\b/

function normalizePosix(filePath: string): string {
  return filePath.split(sep).join('/').replace(/\\/g, '/')
}

function toRelativeImport(fromFile: string, toFile: string): string {
  const rel = normalizePosix(relative(dirname(fromFile), toFile))
  return rel.startsWith('.') ? rel : `./${rel}`
}

function stripLeadingGraphqlComments(text: string): string {
  return text.replace(/^(?:\s|#[^\r\n]*)*/, '')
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
  // Broad fast path: supports aliased imports (`import { graphql as gql }`)
  // and whitespace/comments between tag identifier and backtick.
  if (!code.includes('graphql')) return undefined

  const source = ts.createSourceFile(
    id,
    code,
    ts.ScriptTarget.Latest,
    true,
    id.endsWith('.tsx') || id.endsWith('.jsx') ? ts.ScriptKind.TSX : ts.ScriptKind.TS,
  )

  const graphqlTags = new Set<string>()
  const allIdentifiers = new Set<string>()

  function collectImports(node: ts.Node) {
    if (ts.isIdentifier(node)) {
      allIdentifiers.add(node.text)
    }
    if (
      ts.isImportDeclaration(node)
      && !node.importClause?.isTypeOnly
      && ts.isStringLiteral(node.moduleSpecifier)
      && RELAY_PACKAGES.has(node.moduleSpecifier.text)
    ) {
      const named = node.importClause?.namedBindings
      if (named && ts.isNamedImports(named)) {
        for (const spec of named.elements) {
          if (!spec.isTypeOnly && (spec.propertyName?.text ?? spec.name.text) === 'graphql') {
            graphqlTags.add(spec.name.text)
          }
        }
      }
    }
    ts.forEachChild(node, collectImports)
  }
  collectImports(source)

  if (graphqlTags.size === 0) return undefined

  const edits: { start: number; end: number; text: string }[] = []
  const imports: string[] = []
  let counter = 0

  function addBindingNames(name: ts.BindingName, target: Set<string>) {
    if (ts.isIdentifier(name)) {
      target.add(name.text)
      return
    }
    for (const el of name.elements) {
      if (ts.isBindingElement(el)) addBindingNames(el.name, target)
    }
  }

  function visit(node: ts.Node, shadowed: ReadonlySet<string>) {
    if (
      ts.isTaggedTemplateExpression(node)
      && ts.isIdentifier(node.tag)
      && graphqlTags.has(node.tag.text)
      && !shadowed.has(node.tag.text)
    ) {
      if (!ts.isNoSubstitutionTemplateLiteral(node.template)) {
        throw new Error(`Relay graphql template in ${id} must not contain interpolations.`)
      }
      const match = DEFINITION_RE.exec(stripLeadingGraphqlComments(node.template.text))
      if (!match || !match[1]) {
        throw new Error(`Could not determine GraphQL operation or fragment name in ${id}.`)
      }
      const defName = match[1]
      let ident = `__mascRelay_${defName}_${counter++}`
      while (allIdentifiers.has(ident)) {
        ident = `__mascRelay_${defName}_${counter++}`
      }
      allIdentifiers.add(ident)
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

    let nextShadowed = shadowed
    if (
      ts.isFunctionLike(node)
      || ts.isBlock(node)
      || ts.isForStatement(node)
      || ts.isForInStatement(node)
      || ts.isForOfStatement(node)
      || ts.isCatchClause(node)
    ) {
      const local = new Set<string>(shadowed)
      if (ts.isFunctionLike(node)) {
        if (node.name && ts.isIdentifier(node.name)) local.add(node.name.text)
        for (const param of node.parameters) addBindingNames(param.name, local)
      }
      if (ts.isCatchClause(node) && node.variableDeclaration) {
        addBindingNames(node.variableDeclaration.name, local)
      }
      if (ts.isBlock(node)) {
        for (const stmt of node.statements) {
          if (ts.isVariableStatement(stmt)) {
            for (const decl of stmt.declarationList.declarations) addBindingNames(decl.name, local)
          } else if ((ts.isFunctionDeclaration(stmt) || ts.isClassDeclaration(stmt)) && stmt.name) {
            local.add(stmt.name.text)
          }
        }
      }
      if (local.size !== shadowed.size) nextShadowed = local
    }

    ts.forEachChild(node, (child) => visit(child, nextShadowed))
  }
  visit(source, new Set<string>())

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
