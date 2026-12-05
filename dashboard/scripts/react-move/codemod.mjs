#!/usr/bin/env node
// Rewrites the dashboard's Preact + htm sources for React 19.
//
//   node scripts/react-move/codemod.mjs                 rewrite in place, print a summary
//   node scripts/react-move/codemod.mjs --dry           change nothing, print the same summary
//   node scripts/react-move/codemod.mjs --report f.json also write every count and every "a person decides" site
//
// Two passes. The first rewrites imports and template attributes file by file.
// The second (typed-pass.mjs) needs the whole program type-checked: it renames
// the event type of every handler a template gives to an `on*` attribute, and
// lists each `style` that may hold a string and each state updater that writes
// outside itself.
//
// Running it twice changes nothing the second time. It is here until the open
// pull requests that touch dashboard/ have been moved, then it is deleted.

import { readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join, relative, resolve, sep } from 'node:path'
import ts from 'typescript'
import { scanTemplate } from './htm-scan.mjs'
import { templateEdits } from './templates.mjs'
import { typedPass } from './typed-pass.mjs'
import { BINDING_MODULE, DROPPED_IMPORTS, IMPORTS, TEST_RENDER } from './names.mjs'

const ROOT = resolve(import.meta.dirname, '../..')
const SOURCE_ROOTS = ['src', 'design-system', 'dev', 'dev-fixtures', 'e2e', 'fixtures', 'vitest-setup.ts']
const MODULE_ARGUMENT_CALLS = new Set(['vi.mock', 'vi.doMock', 'vi.importActual', 'vi.unmock', 'import'])
const MAX_IMPORT_LINE = 100

const args = process.argv.slice(2)
const dry = args.includes('--dry')
const reportPath = args.includes('--report') ? args[args.indexOf('--report') + 1] : null

/** @typedef {{ start: number, end: number, text: string }} Edit */
/** @typedef {{ file: string, line: number, kind: string, detail: string }} Finding */

/** @type {Finding[]} */
const findings = []
/** @type {Record<string, number>} */
const domAttributeCounts = {}
/** @type {Record<string, number>} */
const componentAttributeCounts = {}

function listSources(/** @type {string} */ path) {
  if (path.endsWith('.ts') || path.endsWith('.tsx')) return [path]
  /** @type {string[]} */
  const found = []
  let entries
  try {
    entries = readdirSync(path, { withFileTypes: true })
  } catch {
    return found
  }
  for (const entry of entries) {
    if (entry.name === 'node_modules') continue
    const child = join(path, entry.name)
    if (entry.isDirectory()) found.push(...listSources(child))
    else if (/\.tsx?$/.test(entry.name) && !entry.name.endsWith('.d.ts')) found.push(child)
  }
  return found
}

function bindingSpecifier(/** @type {string} */ file) {
  const path = relative(dirname(file), join(ROOT, BINDING_MODULE)).split(sep).join('/')
  return path.startsWith('.') ? path : `./${path}`
}

/** True when `node` names a value or type, as opposed to a property or member. */
function isReference(/** @type {ts.Identifier} */ node) {
  const parent = node.parent
  if (ts.isPropertyAccessExpression(parent) && parent.name === node) return false
  if (ts.isQualifiedName(parent) && parent.right === node) return false
  if (ts.isBindingElement(parent) && parent.propertyName === node) return false
  if ((ts.isPropertyAssignment(parent) || ts.isPropertySignature(parent) || ts.isPropertyDeclaration(parent)
    || ts.isMethodDeclaration(parent) || ts.isMethodSignature(parent) || ts.isEnumMember(parent)) && parent.name === node) return false
  return true
}

function rewrite(/** @type {string} */ file) {
  const source = readFileSync(file, 'utf8')
  const sf = ts.createSourceFile(file, source, ts.ScriptTarget.Latest, true, ts.ScriptKind.TS)
  const shown = relative(ROOT, file).split(sep).join('/')
  const isTest = /\.test\.tsx?$/.test(file) || shown === 'vitest-setup.ts'
  /** @type {Edit[]} */
  const edits = []
  const lineOf = (/** @type {number} */ pos) => sf.getLineAndCharacterOfPosition(pos).line + 1
  const report = (/** @type {number} */ pos, /** @type {string} */ kind, /** @type {string} */ detail) =>
    findings.push({ file: shown, line: lineOf(pos), kind, detail })

  // --- imports -------------------------------------------------------------
  /** module -> local name -> { imported, typeOnly } */
  /** @type {Map<string, Map<string, { imported: string, typeOnly: boolean }>>} */
  const wanted = new Map()
  /** @type {ts.ImportDeclaration[]} */
  const replaced = []
  /** @type {Map<string, string>} */
  const renamed = new Map()
  let testRenderName = ''

  for (const statement of sf.statements) {
    if (!ts.isImportDeclaration(statement) || !ts.isStringLiteral(statement.moduleSpecifier)) continue
    const from = statement.moduleSpecifier.text
    if (DROPPED_IMPORTS.has(from)) {
      replaced.push(statement)
      continue
    }
    const rule = IMPORTS[from]
    if (rule === undefined) continue
    const clause = statement.importClause
    const named = clause?.namedBindings && ts.isNamedImports(clause.namedBindings) ? clause.namedBindings : null
    if (!clause || clause.name || !named) {
      report(statement.getStart(), 'import', `${from}: default, namespace or side-effect import`)
      continue
    }
    /** @type {{ module: string, imported: string, was: string, local: string, typeOnly: boolean }[]} */
    const moves = []
    for (const element of named.elements) {
      const imported = (element.propertyName ?? element.name).text
      let target = typeof rule === 'string' ? /** @type {[string, string]} */ ([rule, imported]) : rule[imported]
      if (from === 'preact' && imported === 'render' && isTest) target = TEST_RENDER
      if (!target) {
        report(element.getStart(), 'import', `${from}: ${imported}`)
        moves.length = 0
        break
      }
      const local = element.propertyName === undefined ? target[1] : element.name.text
      moves.push({
        module: target[0], imported: target[1], was: element.name.text, local,
        typeOnly: clause.isTypeOnly || element.isTypeOnly,
      })
    }
    // One name a person must decide leaves the whole statement as it was.
    if (moves.length === 0) continue
    replaced.push(statement)
    for (const move of moves) {
      if (move.was !== move.local) renamed.set(move.was, move.local)
      if (move.module === TEST_RENDER[0] && move.imported === TEST_RENDER[1] && from === 'preact') testRenderName = move.local
      const module = move.module === BINDING_MODULE ? bindingSpecifier(file) : move.module
      const names = wanted.get(module) ?? new Map()
      const seen = names.get(move.local)
      names.set(move.local, { imported: move.imported, typeOnly: (seen?.typeOnly ?? true) && move.typeOnly })
      wanted.set(module, names)
    }
  }

  if (replaced.length > 0) {
    const semicolon = source.slice(replaced[0].getStart(), replaced[0].end).trimEnd().endsWith(';') ? ';' : ''
    const lines = [...wanted].map(([module, names]) => {
      const allTypes = [...names.values()].every((name) => name.typeOnly)
      const parts = [...names].map(([local, { imported, typeOnly }]) =>
        `${typeOnly && !allTypes ? 'type ' : ''}${imported === local ? local : `${imported} as ${local}`}`)
      const head = allTypes ? 'import type' : 'import'
      const oneLine = `${head} { ${parts.join(', ')} } from '${module}'${semicolon}`
      return oneLine.length <= MAX_IMPORT_LINE ? oneLine
        : `${head} {\n${parts.map((part) => `  ${part},`).join('\n')}\n} from '${module}'${semicolon}`
    })
    replaced.forEach((statement, index) => {
      if (index === 0 && lines.length > 0) {
        edits.push({ start: statement.getStart(), end: statement.end, text: lines.join('\n') })
        return
      }
      const newline = source[statement.end] === '\n' ? 1 : 0
      edits.push({ start: statement.getStart(), end: statement.end + newline, text: '' })
    })
  }

  // --- everything below the imports ---------------------------------------
  const inReplacedImport = (/** @type {ts.Node} */ node) =>
    replaced.some((statement) => node.pos >= statement.pos && node.end <= statement.end)

  const visit = (/** @type {ts.Node} */ node) => {
    if (ts.isIdentifier(node) && renamed.has(node.text) && isReference(node) && !inReplacedImport(node)) {
      if (ts.isShorthandPropertyAssignment(node.parent) || ts.isExportSpecifier(node.parent)) {
        report(node.getStart(), 'rename', `${node.text} is used as a property or export name`)
      } else {
        edits.push({ start: node.getStart(), end: node.end, text: /** @type {string} */ (renamed.get(node.text)) })
      }
    }

    if (ts.isCallExpression(node)) {
      const callee = node.expression.kind === ts.SyntaxKind.ImportKeyword ? 'import' : node.expression.getText(sf)
      const first = node.arguments[0]
      if (MODULE_ARGUMENT_CALLS.has(callee) && first && ts.isStringLiteralLike(first)) moduleString(first)
      if (testRenderName && ts.isIdentifier(node.expression) && node.expression.text === testRenderName) {
        const container = node.arguments[1]
        if (node.arguments.length !== 2) {
          report(node.getStart(), 'test-render', `render() with ${node.arguments.length} argument(s)`)
        } else if (!ts.isObjectLiteralExpression(container)) {
          const text = container.getText(sf)
          edits.push({
            start: container.getStart(), end: container.end,
            text: text === 'container' ? '{ container }' : `{ container: ${text} }`,
          })
        }
      }
    }
    if (ts.isImportTypeNode(node) && ts.isLiteralTypeNode(node.argument) && ts.isStringLiteral(node.argument.literal)) {
      moduleString(node.argument.literal)
    }

    if (ts.isTaggedTemplateExpression(node) && ts.isIdentifier(node.tag) && node.tag.text === 'html') {
      const template = node.template
      const literals = ts.isNoSubstitutionTemplateLiteral(template)
        ? [template] : [template.head, ...template.templateSpans.map((span) => span.literal)]
      const holes = ts.isNoSubstitutionTemplateLiteral(template)
        ? [] : template.templateSpans.map((span) => span.expression)
      const parts = literals.map((literal) => {
        const closing = ts.isTemplateHead(literal) || ts.isTemplateMiddle(literal) ? 2 : 1
        const offset = literal.getStart() + 1
        return { offset, text: source.slice(offset, literal.end - closing) }
      })
      templateEdits({
        elements: scanTemplate(parts), holes, source, edits, report,
        countDom: (name) => { domAttributeCounts[name] = (domAttributeCounts[name] ?? 0) + 1 },
        countComponent: (name) => { componentAttributeCounts[name] = (componentAttributeCounts[name] ?? 0) + 1 },
      })
    }
    ts.forEachChild(node, visit)
  }

  const moduleString = (/** @type {ts.StringLiteralLike} */ literal) => {
    const rule = IMPORTS[literal.text]
    if (rule === undefined && !DROPPED_IMPORTS.has(literal.text)) return
    if (typeof rule === 'string') {
      edits.push({ start: literal.getStart() + 1, end: literal.end - 1, text: rule })
    } else {
      report(literal.getStart(), 'module-string', `'${literal.text}' names a module whose exports move to more than one place`)
    }
  }

  visit(sf)
  if (edits.length === 0) return false

  edits.sort((a, b) => b.start - a.start)
  let output = source
  let floor = Infinity
  for (const edit of edits) {
    if (edit.end > floor) throw new Error(`${shown}: overlapping edits near line ${lineOf(edit.start)}`)
    output = output.slice(0, edit.start) + edit.text + output.slice(edit.end)
    floor = edit.start
  }
  if (output === source) return false
  if (!dry) writeFileSync(file, output)
  return true
}

const files = SOURCE_ROOTS.flatMap((root) => listSources(join(ROOT, root))).sort()
const changed = files.filter(rewrite)

/** @type {Record<string, number>} */
const byKind = {}
for (const finding of findings) byKind[finding.kind] = (byKind[finding.kind] ?? 0) + 1
console.log(`${dry ? 'would change' : 'changed'} ${changed.length} of ${files.length} files`)
console.log('a person decides:', JSON.stringify(byKind))

const handlers = typedPass({ root: ROOT, dry })
console.log(`${dry ? 'would rename' : 'renamed'} the event type of ${handlers.parameters} handler parameters in ${handlers.files.length} files`,
  JSON.stringify(handlers.byType))
if (handlers.unknown.length > 0) console.log('event types with no React name listed:', handlers.unknown.join(', '))
if (handlers.stringStyles.length > 0) console.log('style may be a string, which React refuses:', handlers.stringStyles.join(', '))
if (handlers.writingUpdaters.length > 0) {
  console.log('state updaters that write outside themselves (React may run them later than the setter call):')
  for (const site of handlers.writingUpdaters) console.log(`  ${site}`)
}
if (reportPath) {
  writeFileSync(reportPath, JSON.stringify({
    files: files.length, changed: changed.map((file) => relative(ROOT, file)), byKind, findings,
    domAttributeCounts, componentAttributeCounts, handlers,
  }, null, 1))
}
