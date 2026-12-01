/**
 * Safe pure-TS TeX-to-MathML renderer for Markdown inline `$...$` and display
 * `$$...$$` expressions (RFC-workspace-chat-media-renders-where-it-is-written §3.3).
 *
 * Constructs MathML DOM elements strictly via `createElementNS` (zero `innerHTML`)
 * and returns a typed `Result` so malformed TeX falls back cleanly to raw `<code>`.
 */

import { err, ok, type Result } from '../../lib/result'

const MATHML_NS = 'http://www.w3.org/1998/Math/MathML'
const MAX_TEX_LENGTH = 4096
const MAX_PARSE_DEPTH = 32

const GREEK_SYMBOLS: Readonly<Record<string, string>> = {
  alpha: 'α', beta: 'β', gamma: 'γ', delta: 'δ', epsilon: 'ϵ', varepsilon: 'ε',
  zeta: 'ζ', eta: 'η', theta: 'θ', vartheta: 'ϑ', iota: 'ι', kappa: 'κ',
  lambda: 'λ', mu: 'μ', nu: 'ν', xi: 'ξ', pi: 'π', varpi: 'ϖ', rho: 'ρ',
  sigma: 'σ', varsigma: 'ς', tau: 'τ', upsilon: 'υ', phi: 'ϕ', varphi: 'φ',
  chi: 'χ', psi: 'ψ', omega: 'ω',
  Gamma: 'Γ', Delta: 'Δ', Theta: 'Θ', Lambda: 'Λ', Xi: 'Ξ', Pi: 'Π',
  Sigma: 'Σ', Upsilon: 'Υ', Phi: 'Φ', Psi: 'Ψ', Omega: 'Ω',
}

const OPERATOR_SYMBOLS: Readonly<Record<string, string>> = {
  times: '×', cdot: '·', pm: '±', mp: '∓', div: '÷', ast: '∗', star: '⋆',
  le: '≤', leq: '≤', ge: '≥', geq: '≥', ne: '≠', neq: '≠',
  approx: '≈', equiv: '≡', sim: '∼', simeq: '≃', cong: '≅', propto: '∝',
  infty: '∞', partial: '∂', nabla: '∇',
  to: '→', rightarrow: '→', leftarrow: '←', leftrightarrow: '↔',
  Rightarrow: '⇒', Leftarrow: '⇐', Leftrightarrow: '⇔', mapsto: '↦',
  in: '∈', notin: '∉', ni: '∋', subset: '⊂', subseteq: '⊆', supset: '⊃', supseteq: '⊇',
  cup: '∪', cap: '∩', setminus: '∖', emptyset: '∅',
  forall: '∀', exists: '∃', neg: '¬', land: '∧', lor: '∨',
  sum: '∑', prod: '∏', int: '∫', iint: '∬', iiint: '∭', oint: '∮',
  bigcup: '⋃', bigcap: '⋂',
  ldots: '…', cdots: '⋯', vdots: '⋮', ddots: '⋱', dots: '…',
  langle: '⟨', rangle: '⟩', lfloor: '⌊', rfloor: '⌋', lceil: '⌈', rceil: '⌉',
  ',': '\u2009', ';': '\u2005', '!': '', quad: '\u2001', qquad: '\u2001\u2001',
}

const FUNCTION_NAMES = new Set([
  'sin', 'cos', 'tan', 'cot', 'sec', 'csc', 'arcsin', 'arccos', 'arctan',
  'sinh', 'cosh', 'tanh', 'log', 'ln', 'exp', 'lim', 'limsup', 'liminf',
  'min', 'max', 'sup', 'inf', 'det', 'dim', 'gcd', 'arg', 'deg', 'mod', 'Pr',
])

const MATRIX_DELIMITERS: Readonly<Record<string, readonly [string, string]>> = {
  matrix: ['', ''],
  pmatrix: ['(', ')'],
  bmatrix: ['[', ']'],
  Bmatrix: ['{', '}'],
  vmatrix: ['|', '|'],
  Vmatrix: ['‖', '‖'],
  cases: ['{', ''],
}

type MathNode =
  | { readonly kind: 'mi'; readonly text: string; readonly variant?: string }
  | { readonly kind: 'mn'; readonly text: string }
  | { readonly kind: 'mo'; readonly text: string; readonly stretchy?: boolean }
  | { readonly kind: 'mtext'; readonly text: string }
  | { readonly kind: 'mrow'; readonly children: readonly MathNode[] }
  | { readonly kind: 'mfrac'; readonly num: MathNode; readonly den: MathNode }
  | { readonly kind: 'msqrt'; readonly body: MathNode }
  | { readonly kind: 'mroot'; readonly body: MathNode; readonly index: MathNode }
  | { readonly kind: 'msup'; readonly base: MathNode; readonly sup: MathNode }
  | { readonly kind: 'msub'; readonly base: MathNode; readonly sub: MathNode }
  | { readonly kind: 'msubsup'; readonly base: MathNode; readonly sub: MathNode; readonly sup: MathNode }
  | { readonly kind: 'mtable'; readonly rows: readonly (readonly MathNode[])[]; readonly open: string; readonly close: string }

class TexParser {
  private pos = 0

  constructor(private readonly input: string) {}

  parse(depth = 0): Result<readonly MathNode[], string> {
    if (this.input.length > MAX_TEX_LENGTH) return err('TeX expression exceeds length limit')
    const nodes = this.parseSequence(null, depth)
    if (!nodes.ok) return nodes
    this.skipSpaces()
    if (this.pos < this.input.length) {
      return err(`Unexpected token "${this.input[this.pos]}" at offset ${this.pos}`)
    }
    return nodes
  }

  private skipSpaces(): void {
    while (this.pos < this.input.length && /\s/.test(this.input[this.pos]!)) {
      this.pos += 1
    }
  }

  private parseSequence(stopChar: string | null, depth: number): Result<readonly MathNode[], string> {
    if (depth > MAX_PARSE_DEPTH) return err('TeX nesting too deep')
    const nodes: MathNode[] = []
    while (this.pos < this.input.length) {
      this.skipSpaces()
      if (this.pos >= this.input.length) break
      const ch = this.input[this.pos]!
      if (stopChar && ch === stopChar) {
        return ok(nodes)
      }
      if (ch === '}' || ch === '&' || (ch === '\\' && this.startsWith('\\end{')) || (ch === '\\' && this.startsWith('\\\\'))) {
        if (stopChar === null) {
          if (ch === '}') return err(`Unmatched "}" at offset ${this.pos}`)
          if (ch === '&') {
            this.pos += 1
            nodes.push({ kind: 'mo', text: '&' })
            continue
          }
          if (this.startsWith('\\\\')) {
            this.pos += 2
            nodes.push({ kind: 'mtext', text: ' ' })
            continue
          }
          return err(`Unexpected "\\end" at offset ${this.pos}`)
        }
        return ok(nodes)
      }
      const atom = this.parseAtomWithScripts(depth)
      if (!atom.ok) return atom
      nodes.push(atom.value)
    }
    if (stopChar !== null) {
      return err(`Missing closing "${stopChar}"`)
    }
    return ok(nodes)
  }

  private startsWith(prefix: string): boolean {
    return this.input.startsWith(prefix, this.pos)
  }

  private parseAtomWithScripts(depth: number): Result<MathNode, string> {
    const baseRes = this.parseAtom(depth)
    if (!baseRes.ok) return baseRes
    let base = baseRes.value
    let sub: MathNode | null = null
    let sup: MathNode | null = null

    while (true) {
      this.skipSpaces()
      const ch = this.input[this.pos]
      if (ch === '_' && sub === null) {
        this.pos += 1
        const arg = this.parseAtom(depth + 1)
        if (!arg.ok) return arg
        sub = arg.value
      } else if (ch === '^' && sup === null) {
        this.pos += 1
        const arg = this.parseAtom(depth + 1)
        if (!arg.ok) return arg
        sup = arg.value
      } else {
        break
      }
    }

    if (sub && sup) base = { kind: 'msubsup', base, sub, sup }
    else if (sub) base = { kind: 'msub', base, sub }
    else if (sup) base = { kind: 'msup', base, sup }
    return ok(base)
  }

  private parseGroup(depth: number): Result<MathNode, string> {
    this.skipSpaces()
    if (this.input[this.pos] !== '{') {
      return this.parseAtom(depth + 1)
    }
    this.pos += 1
    const seq = this.parseSequence('}', depth + 1)
    if (!seq.ok) return seq
    if (this.input[this.pos] !== '}') return err('Unclosed "{" group')
    this.pos += 1
    return ok(seq.value.length === 1 ? seq.value[0]! : { kind: 'mrow', children: seq.value })
  }

  private parseRawBraceText(): Result<string, string> {
    this.skipSpaces()
    if (this.input[this.pos] !== '{') return err('Expected "{"')
    this.pos += 1
    let depth = 1
    const start = this.pos
    while (this.pos < this.input.length && depth > 0) {
      const ch = this.input[this.pos]!
      if (ch === '{') depth += 1
      else if (ch === '}') depth -= 1
      if (depth > 0) this.pos += 1
    }
    if (depth !== 0) return err('Unclosed "{" text block')
    const content = this.input.slice(start, this.pos)
    this.pos += 1
    return ok(content)
  }

  private parseEnvironment(envName: string, depth: number): Result<MathNode, string> {
    const delims = MATRIX_DELIMITERS[envName]
    if (!delims) return err(`Unsupported TeX environment "${envName}"`)
    const rows: MathNode[][] = []
    let currentRow: MathNode[] = []
    let currentCell: MathNode[] = []

    const flushCell = () => {
      currentRow.push(currentCell.length === 1 ? currentCell[0]! : { kind: 'mrow', children: currentCell })
      currentCell = []
    }

    const endMarker = `\\end{${envName}}`
    while (this.pos < this.input.length) {
      this.skipSpaces()
      if (this.startsWith(endMarker)) {
        this.pos += endMarker.length
        flushCell()
        rows.push(currentRow)
        return ok({ kind: 'mtable', rows, open: delims[0], close: delims[1] })
      }
      if (this.input[this.pos] === '&') {
        this.pos += 1
        flushCell()
        continue
      }
      if (this.startsWith('\\\\')) {
        this.pos += 2
        flushCell()
        rows.push(currentRow)
        currentRow = []
        continue
      }
      const atom = this.parseAtomWithScripts(depth + 1)
      if (!atom.ok) return atom
      currentCell.push(atom.value)
    }
    return err(`Missing ${endMarker}`)
  }

  private parseAtom(depth: number): Result<MathNode, string> {
    if (depth > MAX_PARSE_DEPTH) return err('TeX nesting too deep')
    this.skipSpaces()
    if (this.pos >= this.input.length) return err('Unexpected end of TeX expression')
    const ch = this.input[this.pos]!

    if (ch === '{') {
      return this.parseGroup(depth)
    }

    if (ch === '\\') {
      this.pos += 1
      if (this.pos >= this.input.length) return err('Trailing backslash')
      const next = this.input[this.pos]!
      if (!/[A-Za-z]/.test(next)) {
        this.pos += 1
        if (next === '{' || next === '}' || next === '|' || next === '%') {
          return ok({ kind: 'mo', text: next })
        }
        const sym = OPERATOR_SYMBOLS[next]
        if (sym !== undefined) return ok({ kind: 'mtext', text: sym })
        return ok({ kind: 'mo', text: next })
      }
      const start = this.pos
      while (this.pos < this.input.length && /[A-Za-z]/.test(this.input[this.pos]!)) {
        this.pos += 1
      }
      const cmd = this.input.slice(start, this.pos)

      if (cmd === 'frac' || cmd === 'dfrac' || cmd === 'tfrac') {
        const num = this.parseGroup(depth + 1)
        if (!num.ok) return num
        const den = this.parseGroup(depth + 1)
        if (!den.ok) return den
        return ok({ kind: 'mfrac', num: num.value, den: den.value })
      }
      if (cmd === 'sqrt') {
        this.skipSpaces()
        let rootIdx: MathNode | null = null
        if (this.input[this.pos] === '[') {
          this.pos += 1
          const idxSeq = this.parseSequence(']', depth + 1)
          if (!idxSeq.ok) return idxSeq
          if (this.input[this.pos] !== ']') return err('Missing closing "]" in \\sqrt')
          this.pos += 1
          rootIdx = idxSeq.value.length === 1 ? idxSeq.value[0]! : { kind: 'mrow', children: idxSeq.value }
        }
        const body = this.parseGroup(depth + 1)
        if (!body.ok) return body
        return ok(rootIdx ? { kind: 'mroot', body: body.value, index: rootIdx } : { kind: 'msqrt', body: body.value })
      }
      if (cmd === 'text' || cmd === 'textrm') {
        const txt = this.parseRawBraceText()
        if (!txt.ok) return txt
        return ok({ kind: 'mtext', text: txt.value })
      }
      if (cmd === 'mathrm' || cmd === 'mathbf' || cmd === 'mathbb' || cmd === 'mathcal' || cmd === 'operatorname') {
        const txt = this.parseRawBraceText()
        if (!txt.ok) return txt
        const variant = cmd === 'mathbf' ? 'bold' : cmd === 'mathbb' ? 'double-struck' : cmd === 'mathcal' ? 'script' : 'normal'
        return ok({ kind: 'mi', text: txt.value, variant })
      }
      if (cmd === 'left' || cmd === 'right') {
        this.skipSpaces()
        const delimCh = this.input[this.pos] ?? ''
        if (delimCh === '.') {
          this.pos += 1
          return ok({ kind: 'mtext', text: '' })
        }
        if (delimCh === '\\') {
          const sym = this.parseAtom(depth + 1)
          return sym
        }
        if (delimCh) {
          this.pos += 1
          return ok({ kind: 'mo', text: delimCh, stretchy: true })
        }
        return err(`Missing delimiter after \\${cmd}`)
      }
      if (cmd === 'begin') {
        const env = this.parseRawBraceText()
        if (!env.ok) return env
        return this.parseEnvironment(env.value.trim(), depth + 1)
      }
      if (GREEK_SYMBOLS[cmd]) {
        return ok({ kind: 'mi', text: GREEK_SYMBOLS[cmd]! })
      }
      if (OPERATOR_SYMBOLS[cmd] !== undefined) {
        return ok({ kind: 'mo', text: OPERATOR_SYMBOLS[cmd]! })
      }
      if (FUNCTION_NAMES.has(cmd)) {
        return ok({ kind: 'mi', text: cmd, variant: 'normal' })
      }
      return err(`Unsupported TeX command "\\${cmd}"`)
    }

    if (/[0-9]/.test(ch)) {
      const start = this.pos
      while (this.pos < this.input.length && /[0-9.]/.test(this.input[this.pos]!)) {
        this.pos += 1
      }
      return ok({ kind: 'mn', text: this.input.slice(start, this.pos) })
    }

    if (/[A-Za-z]/.test(ch)) {
      this.pos += 1
      return ok({ kind: 'mi', text: ch })
    }

    this.pos += 1
    return ok({ kind: 'mo', text: ch === '-' ? '−' : ch })
  }
}

function buildMathElement(doc: Document, node: MathNode): Element {
  switch (node.kind) {
    case 'mi': {
      const el = doc.createElementNS(MATHML_NS, 'mi')
      if (node.variant) el.setAttribute('mathvariant', node.variant)
      el.textContent = node.text
      return el
    }
    case 'mn': {
      const el = doc.createElementNS(MATHML_NS, 'mn')
      el.textContent = node.text
      return el
    }
    case 'mo': {
      const el = doc.createElementNS(MATHML_NS, 'mo')
      if (node.stretchy) el.setAttribute('stretchy', 'true')
      el.textContent = node.text
      return el
    }
    case 'mtext': {
      const el = doc.createElementNS(MATHML_NS, 'mtext')
      el.textContent = node.text
      return el
    }
    case 'mrow': {
      const el = doc.createElementNS(MATHML_NS, 'mrow')
      for (const child of node.children) el.append(buildMathElement(doc, child))
      return el
    }
    case 'mfrac': {
      const el = doc.createElementNS(MATHML_NS, 'mfrac')
      el.append(buildMathElement(doc, node.num), buildMathElement(doc, node.den))
      return el
    }
    case 'msqrt': {
      const el = doc.createElementNS(MATHML_NS, 'msqrt')
      el.append(buildMathElement(doc, node.body))
      return el
    }
    case 'mroot': {
      const el = doc.createElementNS(MATHML_NS, 'mroot')
      el.append(buildMathElement(doc, node.body), buildMathElement(doc, node.index))
      return el
    }
    case 'msup': {
      const el = doc.createElementNS(MATHML_NS, 'msup')
      el.append(buildMathElement(doc, node.base), buildMathElement(doc, node.sup))
      return el
    }
    case 'msub': {
      const el = doc.createElementNS(MATHML_NS, 'msub')
      el.append(buildMathElement(doc, node.base), buildMathElement(doc, node.sub))
      return el
    }
    case 'msubsup': {
      const el = doc.createElementNS(MATHML_NS, 'msubsup')
      el.append(buildMathElement(doc, node.base), buildMathElement(doc, node.sub), buildMathElement(doc, node.sup))
      return el
    }
    case 'mtable': {
      const row = doc.createElementNS(MATHML_NS, 'mrow')
      if (node.open) {
        const open = doc.createElementNS(MATHML_NS, 'mo')
        open.setAttribute('stretchy', 'true')
        open.textContent = node.open
        row.append(open)
      }
      const table = doc.createElementNS(MATHML_NS, 'mtable')
      for (const cells of node.rows) {
        const mtr = doc.createElementNS(MATHML_NS, 'mtr')
        for (const cell of cells) {
          const mtd = doc.createElementNS(MATHML_NS, 'mtd')
          mtd.append(buildMathElement(doc, cell))
          mtr.append(mtd)
        }
        table.append(mtr)
      }
      row.append(table)
      if (node.close) {
        const close = doc.createElementNS(MATHML_NS, 'mo')
        close.setAttribute('stretchy', 'true')
        close.textContent = node.close
        row.append(close)
      }
      return row
    }
  }
}

export function renderTexToMathMl(
  doc: Document,
  tex: string,
  displayMode: boolean,
): Result<Element, string> {
  const trimmed = tex.trim()
  if (!trimmed) return err('Empty TeX expression')
  const parsed = new TexParser(trimmed).parse()
  if (!parsed.ok) return parsed
  const math = doc.createElementNS(MATHML_NS, 'math')
  math.setAttribute('display', displayMode ? 'block' : 'inline')
  for (const node of parsed.value) {
    math.append(buildMathElement(doc, node))
  }
  return ok(math)
}
