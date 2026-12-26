// The rules of the style sheets, each once, with the conditions around it and
// the elements that it applies to. Runs inside the laid-out page, so it holds
// everything it uses.

/** A rule as the browser keeps it. */
export interface Rule {
  /** `foundation`, `sheet`, or a part by its name. */
  readonly of: string
  /** The conditions that it stands under, such as `@media (width < 900px)`. */
  readonly when: string
  /** Whether they hold in this frame. */
  readonly on: boolean
  readonly selector: string
  readonly sets: Readonly<Record<string, string>>
  /** It applies to nothing that is drawn: `now`, because it waits for a state such as hover, or `ever`. */
  readonly idle?: 'now' | 'ever'
}

export interface Rules {
  readonly rules: readonly Rule[]
  /** Places in that list, by the mark of the element that they apply to. One without a mark counts for the one that holds it. */
  readonly applied: ReadonlyMap<string, ReadonlySet<number>>
}

/** `MARK` is the attribute that holds the mark of an element, and `whole` gives a value as it is kept. */
export function readRules(MARK: string, whole: (value: string) => string): Rules {
  const rules: Rule[] = [], targets: string[] = []
  /** The declarations, as far as they can be told apart: no semicolon in quotes or brackets ends one. */
  const written = (style: CSSStyleDeclaration): Record<string, string> => {
    const sets: Record<string, string> = {}, text = `${style.cssText};`
    let depth = 0, quote = '', from = 0
    for (let i = 0; i < text.length; i++) {
      const c = text[i]!
      if (quote) { if (c === quote && text[i - 1] !== '\\') quote = '' }
      else if (c === '"' || c === "'") quote = c
      else if (c === '(') depth++
      else if (c === ')') depth--
      else if (c === ';' && depth <= 0) {
        const one = text.slice(from, i), colon = one.indexOf(':')
        if (colon > 0) sets[one.slice(0, colon).trim()] = whole(one.slice(colon + 1).trim())
        from = i + 1
      }
    }
    return sets
  }
  /** A selector without what the styles draw beside an element, so that it finds the element. */
  const plain = (selector: string) => selector.replace(/(^|[\s,>+~(])::[\w-]+(\([^()]*\))?/g, '$1*').replace(/::[\w-]+(\([^()]*\))?/g, '')
  const nested = (selector: string, around: string): string => {
    if (!around) return selector
    return selector.includes('&') ? selector.replaceAll('&', `:is(${around})`) : `:is(${around}) ${selector}`
  }
  const add = (rule: Rule, target: string) => { rules.push(rule); targets.push(target) }
  const walk = (list: CSSRuleList, of: string, when: string, on: boolean, around: string) => {
    const under = (more: string) => `${when} ${more}`.trim()
    for (const rule of list) {
      if (rule instanceof CSSStyleRule) {
        const selector = nested(rule.selectorText, around)
        // Of what lies under every sheet only the page itself follows the names.
        if (of !== 'foundation' || selector === 'body') add({ of, when, on, selector, sets: written(rule.style) }, plain(selector))
        if (rule.cssRules.length) walk(rule.cssRules, of, when, on, selector)
      } else if (rule instanceof CSSKeyframesRule) {
        const sets: Record<string, string> = {}
        for (const step of rule.cssRules) if (step instanceof CSSKeyframeRule) sets[step.keyText] = whole(step.style.cssText)
        add({ of, when, on, selector: `@keyframes ${rule.name}`, sets }, '')
      } else if (rule instanceof CSSMediaRule) walk(rule.cssRules, of, under(`@media ${rule.media.mediaText}`), on && matchMedia(rule.media.mediaText).matches, around)
      else if (rule instanceof CSSSupportsRule) walk(rule.cssRules, of, under(`@supports ${rule.conditionText}`), on && CSS.supports(rule.conditionText), around)
      else if (rule instanceof CSSLayerBlockRule) walk(rule.cssRules, of, when, on, around)
      // Whether a container is wide enough is not asked: its rules may apply.
      else if ('cssRules' in rule) walk((rule as CSSGroupingRule).cssRules, of, under(rule.cssText.slice(0, rule.cssText.indexOf('{')).trim()), on, around)
      // What stands in a rule after a rule that is nested in it.
      else if ('style' in rule && around) add({ of, when, on, selector: around, sets: written(rule.style as CSSStyleDeclaration) }, plain(around))
    }
  }
  for (const sheet of document.styleSheets) {
    const own = sheet.ownerNode, from = own instanceof Element ? own.getAttribute('data-from') ?? own.getAttribute('data-part-style') : null
    // A sheet with an address was refused, and the fonts are told elsewhere.
    if (!sheet.href && from !== 'fonts') walk(sheet.cssRules, from ?? 'sheet', '', true, '')
  }
  const STATES = [
    'hover', 'active', 'focus', 'focus-visible', 'focus-within', 'visited', 'target', 'open', 'popover-open', 'modal',
    'checked', 'indeterminate', 'disabled', 'invalid', 'valid', 'user-invalid', 'user-valid', 'placeholder-shown', 'autofill',
  ]
  const IN_STATE = new RegExp(`:(?:${STATES.join('|')})(?![\\w-])`, 'g')
  /** The selector for an element in any state. */
  const anyhow = (selector: string) => selector.replace(IN_STATE, '').replace(/(^|[\s,>+~(])(?=[\s,>+~)]|$)/g, '$1*')
  const find = (selector: string): Element[] => { try { return selector ? [...document.querySelectorAll(selector)] : [] } catch { return [] } }
  const markOf = (e: Element) => e.closest(`[${MARK}]`)?.getAttribute(MARK) ?? (e === document.documentElement ? 'html' : document.body.contains(e) ? 'body' : '')
  const applied = new Map<string, Set<number>>()
  targets.forEach((target, i) => {
    const all = find(target), rule = rules[i]!
    for (const e of all) {
      const mark = markOf(e), known = applied.get(mark)
      if (known) known.add(i); else applied.set(mark, new Set([i]))
    }
    if (!all.length && target && rule.on) rules[i] = { ...rule, idle: find(anyhow(target)).length ? 'now' : 'ever' }
  })
  return { rules, applied }
}
