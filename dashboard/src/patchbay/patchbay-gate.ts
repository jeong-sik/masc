/**
 * A gate: the condition a cable or a GATE utility waits for. The server keeps it as text
 * (`Patchbay_toml.parse_gate`), and this file is the only one here that reads or writes that text:
 *
 *   true | false | approval_clear | group_has_idle:<group> | goal_phase:<goal>=<phase>
 *   not(<gate>) | all(<gate>,…)
 */

/** A condition with no gate inside it. */
export type GateLeaf =
  | { readonly kind: 'const'; readonly open: boolean }
  | { readonly kind: 'approval_clear' }
  | { readonly kind: 'group_has_idle'; readonly groupId: string }
  | { readonly kind: 'goal_phase'; readonly goalId: string; readonly phase: string }

export type Gate =
  | GateLeaf
  | { readonly kind: 'not'; readonly gate: Gate }
  | { readonly kind: 'all'; readonly gates: readonly Gate[] }

/** The parts between the commas that stand outside every bracket. Null when the brackets do not pair up. */
function splitTopLevelCommas(text: string): readonly string[] | null {
  const parts: string[] = []
  let depth = 0
  let start = 0
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i]
    if (ch === '(') depth += 1
    else if (ch === ')') {
      depth -= 1
      if (depth < 0) return null
    } else if (ch === ',' && depth === 0) {
      parts.push(text.slice(start, i))
      start = i + 1
    }
  }
  if (depth !== 0) return null
  parts.push(text.slice(start))
  return parts
}

function leafOf(text: string): GateLeaf | null {
  if (text === 'true' || text === 'false') return { kind: 'const', open: text === 'true' }
  if (text === 'approval_clear') return { kind: 'approval_clear' }
  const colon = text.indexOf(':')
  if (colon < 0 || /[(),]/.test(text)) return null
  const value = text.slice(colon + 1)
  switch (text.slice(0, colon)) {
    case 'group_has_idle':
      return value === '' ? null : { kind: 'group_has_idle', groupId: value }
    case 'goal_phase': {
      const eq = value.indexOf('=')
      const phase = value.slice(eq + 1)
      return eq < 1 || phase === '' ? null : { kind: 'goal_phase', goalId: value.slice(0, eq), phase }
    }
    default:
      return null
  }
}

function gateOf(raw: string): Gate | null {
  const text = raw.trim()
  const inside = (opener: string) =>
    text.startsWith(opener) && text.endsWith(')') ? splitTopLevelCommas(text.slice(opener.length, -1)) : null
  const negated = inside('not(')
  if (negated !== null) {
    const gate = negated.length === 1 ? gateOf(negated[0]!) : null
    return gate === null ? null : { kind: 'not', gate }
  }
  const together = inside('all(')
  if (together === null) return leafOf(text)
  const gates: Gate[] = []
  for (const part of together) {
    const gate = gateOf(part)
    if (gate === null) return null
    gates.push(gate)
  }
  return { kind: 'all', gates }
}

/** Null when the text is not a gate. No text is no condition, so it reads as open. */
export function parseGate(raw: string | null): Gate | null {
  return raw === null || raw.trim() === '' ? { kind: 'const', open: true } : gateOf(raw)
}

export function gateText(gate: Gate): string {
  switch (gate.kind) {
    case 'const':
      return String(gate.open)
    case 'approval_clear':
      return 'approval_clear'
    case 'group_has_idle':
      return `group_has_idle:${gate.groupId}`
    case 'goal_phase':
      return `goal_phase:${gate.goalId}=${gate.phase}`
    case 'not':
      return `not(${gateText(gate.gate)})`
    case 'all':
      return `all(${gate.gates.map(gateText).join(',')})`
  }
}

/** Compare the conditions as written by the gate editor, including its two spellings of always open. */
export function sameGate(left: string | null, right: string | null): boolean {
  if (left === right) return true
  const a = parseGate(left)
  const b = parseGate(right)
  return a !== null && b !== null && gateText(a) === gateText(b)
}

/** The gate that opens only while every one of these does. Null when there is none. */
export function everyGate(gates: readonly string[]): string | null {
  return gates.length > 1 ? `all(${gates.join(',')})` : gates[0] ?? null
}

/** Whether a signal can be held here: the gate is neither missing nor always open. */
export function hasGate(raw: string | null): boolean {
  const gate = parseGate(raw)
  return !(gate?.kind === 'const' && gate.open)
}

/** The conditions a gate is made of, whatever `not` and `all` stand around them. */
export function gateLeaves(raw: string | null): readonly GateLeaf[] {
  const leaves = (gate: Gate): readonly GateLeaf[] => {
    switch (gate.kind) {
      case 'not':
        return leaves(gate.gate)
      case 'all':
        return gate.gates.flatMap(leaves)
      case 'const':
      case 'approval_clear':
      case 'group_has_idle':
      case 'goal_phase':
        return [gate]
    }
  }
  const gate = parseGate(raw)
  return gate === null ? [] : leaves(gate)
}
