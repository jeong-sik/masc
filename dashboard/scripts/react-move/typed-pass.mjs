// Second pass of the move: what only the type checker can tell.
//
// 1. The type of the event an `on*` handler receives.
//
// A handler written for Preact names the DOM's event type, `(e: KeyboardEvent)`.
// React hands the same handler its own synthetic event, which lacks some of the
// DOM event's properties (isComposing, composedPath, offsetX, ...). htm
// templates are not type-checked, so the old annotation still compiles and the
// missing property reads as undefined.
//
// This pass finds every function that reaches an `on*` attribute in a template
// and renames the type of its first parameter to React's. After it, tsc reports
// each use of a property the synthetic event does not have, and each place a
// renamed handler is also given to addEventListener.
//
// 2. Each DOM element whose `style` may be a string. React takes an object
// there and throws on a string when the element renders. The first pass
// rewrites a string it can see in the template; a variable or a call that holds
// one is only visible to the type checker.
//
// 3. Each updater given to a useState setter that writes to something declared
// outside itself. Preact ran the updater inside the setter; React may run it
// later, during render, so code that reads the written value on the next line
// reads the old one. A person decides: most are harmless mirrors, and the ones
// that are not use useEagerState (src/lib/eager-state.ts).

import { readFileSync, writeFileSync } from 'node:fs'
import { join, relative, sep } from 'node:path'
import ts from 'typescript'
import { scanTemplate } from './htm-scan.mjs'
import { EVENT_TYPES } from './names.mjs'

const REACT = 'react'
const HANDLER_ATTRIBUTE = /^on[A-Z]/
const MUTATING_METHODS = new Set(['push', 'pop', 'shift', 'unshift', 'splice', 'sort', 'reverse', 'fill', 'set', 'add', 'delete', 'clear'])
const MAX_IMPORT_LINE = 100

/** @typedef {{ start: number, end: number, text: string }} Edit */

/**
 * @param {{ root: string, dry: boolean }} options
 * @returns {{ files: string[], parameters: number, byType: Record<string, number>, unknown: string[], stringStyles: string[], writingUpdaters: string[] }}
 */
export function typedPass({ root, dry }) {
  const config = ts.parseJsonConfigFileContent(
    ts.readConfigFile(join(root, 'tsconfig.json'), ts.sys.readFile).config, ts.sys, root,
  )
  const program = ts.createProgram(config.fileNames, config.options)
  const checker = program.getTypeChecker()
  const isOurs = (/** @type {ts.SourceFile} */ sf) => !sf.isDeclarationFile && !sf.fileName.includes('/node_modules/')

  /** @type {Map<ts.SourceFile, Edit[]>} */
  const edits = new Map()
  /** file -> local name -> the name react exports it under */
  /** @type {Map<ts.SourceFile, Map<string, string>>} */
  const imports = new Map()
  /** @type {Set<ts.ParameterDeclaration>} */
  const retyped = new Set()
  /** @type {Record<string, number>} */
  const byType = {}
  /** @type {Set<string>} */
  const unknown = new Set()
  /** @type {string[]} */
  const stringStyles = []
  const mayBeString = (/** @type {ts.Type} */ type) =>
    (type.isUnion() ? type.types : [type]).some((part) => (part.flags & (ts.TypeFlags.StringLike | ts.TypeFlags.Any | ts.TypeFlags.Unknown)) !== 0)

  /** @type {string[]} */
  const writingUpdaters = []
  /** The variable a write lands on: `a` for `a = 1`, `a.b.c = 1`, `a.b.push(1)`. */
  const written = (/** @type {ts.Expression} */ target) => {
    let base = target
    while (ts.isPropertyAccessExpression(base) || ts.isElementAccessExpression(base) || ts.isNonNullExpression(base) || ts.isParenthesizedExpression(base)) {
      base = base.expression
    }
    return ts.isIdentifier(base) ? base : null
  }
  /** What an updater writes that was declared outside it. */
  const outsideWrites = (/** @type {ts.ArrowFunction | ts.FunctionExpression} */ updater) => {
    const sf = updater.getSourceFile()
    const declaredOutside = (/** @type {ts.Expression} */ target) => {
      const base = written(target)
      const declarations = base ? checker.getSymbolAtLocation(base)?.declarations ?? [] : []
      return declarations.length > 0
        && declarations.every((declaration) => declaration.getSourceFile() !== sf || declaration.pos < updater.pos || declaration.end > updater.end)
    }
    /** @type {Set<string>} */
    const found = new Set()
    const walk = (/** @type {ts.Node} */ node) => {
      if (ts.isBinaryExpression(node) && node.operatorToken.kind >= ts.SyntaxKind.FirstAssignment
        && node.operatorToken.kind <= ts.SyntaxKind.LastAssignment) {
        if (declaredOutside(node.left)) found.add(node.left.getText(sf))
      } else if ((ts.isPrefixUnaryExpression(node) || ts.isPostfixUnaryExpression(node))
        && (node.operator === ts.SyntaxKind.PlusPlusToken || node.operator === ts.SyntaxKind.MinusMinusToken)) {
        if (declaredOutside(node.operand)) found.add(node.operand.getText(sf))
      } else if (ts.isCallExpression(node) && ts.isPropertyAccessExpression(node.expression)
        && MUTATING_METHODS.has(node.expression.name.text) && declaredOutside(node.expression.expression)) {
        found.add(`${node.expression.getText(sf)}()`)
      }
      ts.forEachChild(node, walk)
    }
    walk(updater.body)
    return [...found]
  }

  /** The type references a parameter's annotation is made of: `A`, `A | B`, `A & B`. */
  const references = (/** @type {ts.TypeNode} */ type) => {
    if (ts.isTypeReferenceNode(type) && ts.isIdentifier(type.typeName)) return [type]
    if (ts.isUnionTypeNode(type) || ts.isIntersectionTypeNode(type)) return type.types.flatMap(references)
    if (ts.isParenthesizedTypeNode(type)) return references(type.type)
    return []
  }
  const declaredIn = (/** @type {ts.TypeReferenceNode} */ reference, /** @type {(sf: ts.SourceFile) => boolean} */ test) =>
    (checker.getSymbolAtLocation(reference.typeName)?.declarations ?? []).some((declaration) => test(declaration.getSourceFile()))
  const isDomType = (/** @type {ts.TypeReferenceNode} */ reference) =>
    declaredIn(reference, (sf) => program.isSourceFileDefaultLibrary(sf))

  /** True when the function this parameter belongs to is already known to receive React's event. */
  const receivesReactEvent = (/** @type {ts.ParameterDeclaration} */ parameter) => {
    if (retyped.has(parameter)) return true
    // A library's component declares its handlers with React's own types.
    if (!isOurs(parameter.getSourceFile())) return true
    return parameter.type !== undefined
      && references(parameter.type).some((reference) => declaredIn(reference, (sf) => sf.fileName.includes('/@types/react/')))
  }

  const retype = (/** @type {ts.ParameterDeclaration | undefined} */ parameter) => {
    if (!parameter?.type || retyped.has(parameter)) return false
    const sf = parameter.getSourceFile()
    if (!isOurs(sf)) return false
    let changed = false
    for (const reference of references(parameter.type)) {
      if (!isDomType(reference)) continue
      const name = /** @type {ts.Identifier} */ (reference.typeName).text
      const target = EVENT_TYPES[name]
      if (target === undefined) {
        if (name.endsWith('Event')) unknown.add(`${name} at ${relative(root, sf.fileName)}:${sf.getLineAndCharacterOfPosition(reference.getStart()).line + 1}`)
        continue
      }
      const [imported, local] = target
      const fileEdits = edits.get(sf) ?? []
      fileEdits.push({ start: reference.typeName.getStart(), end: reference.typeName.end, text: local })
      edits.set(sf, fileEdits)
      const fileImports = imports.get(sf) ?? new Map()
      fileImports.set(local, imported)
      imports.set(sf, fileImports)
      byType[name] = (byType[name] ?? 0) + 1
      changed = true
    }
    if (changed) retyped.add(parameter)
    return changed
  }

  /** The first parameter of every function a value of this type may be, wherever that function is declared. */
  const firstParameters = (/** @type {ts.Type} */ maybe) => {
    const type = checker.getNonNullableType(maybe)
    const parts = type.isUnion() ? type.types : [type]
    /** @type {ts.ParameterDeclaration[]} */
    const found = []
    for (const part of parts) {
      for (const signature of part.getCallSignatures()) {
        const declaration = signature.declaration
        if (!declaration || !('parameters' in declaration)) continue
        const first = declaration.parameters[0]
        if (first && ts.isParameter(first) && first.name.getText() !== 'this') found.push(first)
      }
    }
    return found
  }

  /** The handler a component declares for the attribute `name`: the first parameter of each of its signatures. */
  const componentHandlerParameters = (/** @type {ts.Expression} */ tag, /** @type {string} */ name) => {
    const component = checker.getTypeAtLocation(tag)
    /** @type {ts.Type[]} */
    const propsTypes = []
    for (const signature of component.getCallSignatures()) {
      const props = signature.parameters[0]
      if (props) propsTypes.push(checker.getTypeOfSymbolAtLocation(props, tag))
    }
    for (const signature of component.getConstructSignatures()) {
      const props = signature.getReturnType().getProperty('props')
      if (props) propsTypes.push(checker.getTypeOfSymbolAtLocation(props, tag))
    }
    return propsTypes.flatMap((propsType) => {
      const property = checker.getPropertyOfType(propsType, name)
      return property ? firstParameters(checker.getTypeOfSymbolAtLocation(property, tag)) : []
    })
  }

  /** The type of each value a DOM element is given as a handler. */
  /** @type {ts.Type[]} */
  const onDomElements = []
  /** @type {{ handler: ts.Type, tag: ts.Expression, name: string }[]} */
  const onComponents = []

  for (const sf of program.getSourceFiles()) {
    if (!isOurs(sf)) continue
    const visit = (/** @type {ts.Node} */ node) => {
      const updater = ts.isCallExpression(node) && ts.isIdentifier(node.expression) ? node.arguments[0] : undefined
      if (updater && (ts.isArrowFunction(updater) || ts.isFunctionExpression(updater))
        // `Dispatch` is the type of a useState setter. useEagerState's setter runs its updater at once and has its own type.
        && checker.getTypeAtLocation(/** @type {ts.CallExpression} */ (node).expression).aliasSymbol?.name === 'Dispatch') {
        const writes = outsideWrites(updater)
        if (writes.length > 0) {
          writingUpdaters.push(`${relative(root, sf.fileName).split(sep).join('/')}:${sf.getLineAndCharacterOfPosition(node.getStart()).line + 1} ${writes.join(', ')}`)
        }
      }
      if (ts.isTaggedTemplateExpression(node) && ts.isIdentifier(node.tag) && node.tag.text === 'html'
        && !ts.isNoSubstitutionTemplateLiteral(node.template)) {
        const template = node.template
        const holes = template.templateSpans.map((span) => span.expression)
        const parts = [template.head, ...template.templateSpans.map((span) => span.literal)].map((literal) => {
          const closing = ts.isTemplateHead(literal) || ts.isTemplateMiddle(literal) ? 2 : 1
          const offset = literal.getStart() + 1
          return { offset, text: sf.text.slice(offset, literal.end - closing) }
        })
        for (const element of scanTemplate(parts)) {
          // A custom element is handed the DOM's own event.
          if (element.tag?.includes('-')) continue
          const tag = element.tag === null ? holes[element.tagHole - 1] : undefined
          const given = (/** @type {string} */ name, /** @type {ts.Type} */ handler) => {
            if (tag === undefined) onDomElements.push(handler)
            else onComponents.push({ handler, tag, name })
          }
          for (const attribute of element.attrs) {
            if (attribute.holes.length !== 1 || attribute.staticText !== '') continue
            const value = holes[attribute.holes[0] - 1]
            if (tag === undefined && attribute.name === 'style' && mayBeString(checker.getTypeAtLocation(value))) {
              stringStyles.push(`${relative(root, sf.fileName).split(sep).join('/')}:${sf.getLineAndCharacterOfPosition(value.getStart()).line + 1}`)
            }
            if (HANDLER_ATTRIBUTE.test(attribute.name)) given(attribute.name, checker.getTypeAtLocation(value))
          }
          // `...${props}`: each handler among the properties is given under its own name.
          for (const hole of element.spreads) {
            const spread = holes[hole - 1]
            for (const property of checker.getPropertiesOfType(checker.getTypeAtLocation(spread))) {
              if (HANDLER_ATTRIBUTE.test(property.name)) given(property.name, checker.getTypeOfSymbolAtLocation(property, spread))
            }
          }
        }
      }
      ts.forEachChild(node, visit)
    }
    visit(sf)
  }

  for (const handler of onDomElements) firstParameters(handler).forEach(retype)
  // A component hands its handler React's event when it gives that handler to a
  // DOM element, or to another component that does. Each round follows one
  // more component outwards.
  for (let progress = true; progress;) {
    progress = false
    for (const { handler, tag, name } of onComponents) {
      if (!componentHandlerParameters(tag, name).some(receivesReactEvent)) continue
      for (const parameter of firstParameters(handler)) {
        if (retype(parameter)) progress = true
      }
    }
  }

  for (const [sf, needed] of imports) {
    const edit = importEdit(sf, needed)
    if (edit) /** @type {Edit[]} */ (edits.get(sf)).push(edit)
  }
  /** @type {string[]} */
  const files = []
  for (const [sf, fileEdits] of edits) {
    fileEdits.sort((a, b) => b.start - a.start)
    let output = sf.text
    for (const edit of fileEdits) output = output.slice(0, edit.start) + edit.text + output.slice(edit.end)
    if (output === readFileSync(sf.fileName, 'utf8')) continue
    if (!dry) writeFileSync(sf.fileName, output)
    files.push(relative(root, sf.fileName).split(sep).join('/'))
  }
  return {
    files: files.sort(), parameters: retyped.size, byType, unknown: [...unknown].sort(),
    stringStyles: stringStyles.sort(), writingUpdaters: writingUpdaters.sort(),
  }
}

/** Adds the type names a file now uses to its import from 'react', or writes that import. */
function importEdit(/** @type {ts.SourceFile} */ sf, /** @type {Map<string, string>} */ needed) {
  const fromReact = sf.statements.filter((statement) =>
    ts.isImportDeclaration(statement) && ts.isStringLiteral(statement.moduleSpecifier)
    && statement.moduleSpecifier.text === REACT && statement.importClause?.namedBindings !== undefined
    && ts.isNamedImports(statement.importClause.namedBindings))
  const elementsOf = (/** @type {ts.Statement} */ statement) =>
    /** @type {ts.NamedImports} */ (/** @type {ts.ImportDeclaration} */ (statement).importClause?.namedBindings).elements
  const have = new Set(fromReact.flatMap((statement) => elementsOf(statement).map((element) => element.name.text)))
  const missing = [...needed].filter(([local]) => !have.has(local))
    .map(([local, imported]) => (imported === local ? local : `${imported} as ${local}`))
  if (missing.length === 0) return null

  const imported = sf.statements.filter(ts.isImportDeclaration)
  const last = imported[imported.length - 1]
  const semicolon = last !== undefined && sf.text.slice(last.getStart(), last.end).trimEnd().endsWith(';') ? ';' : ''
  const statementText = (/** @type {string} */ head, /** @type {string[]} */ parts) => {
    const oneLine = `${head} { ${parts.join(', ')} } from '${REACT}'${semicolon}`
    return oneLine.length <= MAX_IMPORT_LINE ? oneLine
      : `${head} {\n${parts.map((part) => `  ${part},`).join('\n')}\n} from '${REACT}'${semicolon}`
  }

  const host = /** @type {ts.ImportDeclaration | undefined} */ (
    fromReact.find((statement) => /** @type {ts.ImportDeclaration} */ (statement).importClause?.isTypeOnly) ?? fromReact[0])
  if (host === undefined) {
    const text = statementText('import type', missing)
    return last === undefined ? { start: 0, end: 0, text: `${text}\n` } : { start: last.end, end: last.end, text: `\n${text}` }
  }
  const typeOnly = host.importClause?.isTypeOnly === true
  const defaultName = host.importClause?.name ? `${host.importClause.name.text}, ` : ''
  const parts = [
    ...elementsOf(host).map((element) => element.getText(sf)),
    ...missing.map((part) => (typeOnly ? part : `type ${part}`)),
  ]
  return { start: host.getStart(sf), end: host.end, text: statementText(`${typeOnly ? 'import type' : 'import'} ${defaultName}`.trimEnd(), parts) }
}
