// The content of each HTML <template> directly under `root`. An SVG or MathML
// element named template has no content.
export function htmlTemplateContents(root: Document | DocumentFragment): DocumentFragment[] {
  return [...root.querySelectorAll('template')].flatMap(template =>
    template instanceof HTMLTemplateElement ? [template.content] : [])
}

const XHTML_NAMESPACE = 'http://www.w3.org/1999/xhtml'

// Call once per parsed document, before serialization. The HTML parser drops
// a newline that comes right after a <pre>, <textarea>
// or <listing> start tag, and outerHTML does not write one back. A text that
// starts with a newline gets one more here, so the next parse reads the
// text the author wrote. Elements of the same name in SVG or MathML lose
// nothing and are left alone.
export function keepLeadingNewlines(root: Document | DocumentFragment): void {
  for (const el of root.querySelectorAll('pre, textarea, listing')) {
    if (el.namespaceURI !== XHTML_NAMESPACE) continue
    const first = el.firstChild
    if (first !== null && first.nodeType === Node.TEXT_NODE && first.textContent?.startsWith('\n')) {
      first.textContent = `\n${first.textContent}`
    }
  }
  for (const content of htmlTemplateContents(root)) {
    keepLeadingNewlines(content)
  }
}

export function isInsideSynthesizedChart(el: Element): boolean {
  return el.closest('.masc-chart-wrap, [data-masc-chart-preview]') !== null
}
