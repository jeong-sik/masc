// How somebody begins to build with a design: what to open first, and the lines
// that load it in a page or in a site of React. DESIGN.md has it before the rest.
import { picture } from '../compose.ts'
import { attributeOf, isElement, nodesOf, partOf, written } from '../tree.ts'
import { type Component, type Components, PAGE, partAt, withNeeds } from './components/part.ts'

/** Lines of code. The fence is longer than any inside. */
function fenced(language: string, lines: readonly string[]): string {
  const text = lines.join('\n'), fence = '`'.repeat(Math.max(2, ...[...text.matchAll(/`+/g)].map(m => m[0].length)) + 1)
  return `${fence}${language}\n${text}\n${fence}`
}

/** A longer one says less than sheet.html does. */
const LONGEST_EXAMPLE = 400
/** The shortest use of a part in the page that a page without a framework can have as well, and what it needs. */
function exampleIn(components: Components, address: Begins['address']): { readonly markup: string; readonly needs: readonly Component[] } | undefined {
  const page = components.get(PAGE)
  return [...(page ? nodesOf(page.tree) : [])].flatMap(node => {
    // One that says a slot stands in another part.
    if (!isElement(node) || !partAt(components, node) || attributeOf(node, 'slot') !== undefined) return []
    const alone = partOf(''), needs = withNeeds([...nodesOf(node)].flatMap(n => partAt(components, n)?.name ?? []), components)
    alone.childNodes = [node]
    if (!needs.every(c => c.element)) return []
    // The example is pasted beside the release. Leave the component tree unchanged.
    const example = partOf(written(alone))
    if (picture(example, address).length) return []
    const markup = written(example)
    return markup.length <= LONGEST_EXAMPLE ? [{ markup, needs }] : []
  }).sort((a, b) => a.markup.length - b.markup.length)[0]
}

export interface Begins {
  /** The folder of the files. */
  readonly name: string
  /** What the foundation is called. */
  readonly foundation: string | undefined
  readonly components: Components
  /** What each of them is called in React. */
  readonly called: ReadonlyMap<string, string>
  readonly files: ReadonlySet<string>
  readonly address: (picture: string) => string | undefined
}

export function beginning({ name, foundation, components, called, files, address }: Begins): string[] {
  const page = called.get(PAGE) ?? PAGE, hasParts = components.size > 1, example = exampleIn(components, address), wears = `data-wear="${foundation}"`
  const styles = (needs: readonly Component[]) => [
    ...['ground.css', 'foundation.css', 'fonts.css'].filter(file => files.has(file)),
    ...needs.flatMap(c => (c.css ? [`components/${c.name === PAGE ? page : c.name}.css`] : [])),
  ]
  return [
    '## How to begin',
    `Open \`page.html\` to see it. It has everything inside. To build with it, put this folder beside your pages. Lines break by the language of a page, so give yours the \`lang\` that \`sheet.html\` has.${foundation ? ` A page that loads its styles wears the design as a whole. Where an element has \`${wears}\`, only that one does, with the paper, ink and text of the page, and the site around it stays as it was.` : ''}`,
    '### Without a framework',
    `Begin with \`sheet.html\`, the page as it was written, with the files beside it. A rule in its head lets it load those files and nothing else, so take that out when the site needs more.${example ? ' A part goes into a page of your own like this:' : ''}`,
    ...(example ? [fenced('html', [
      ...styles(example.needs).map(file => `<link rel="stylesheet" href="${name}/${file}">`),
      ...example.needs.map(c => `<script src="${name}/components/${c.name}.js" defer></script>`),
      '', ...(foundation ? [`<div ${wears}>`, example.markup, '</div>'] : [example.markup]),
    ])] : []),
    '### In React 19',
    `The page is a component${hasParts ? `, and so is each part. \`components/${page}.tsx\` shows them in use` : ''}. The style sheets are loaded once, where the site begins, in this order:`,
    fenced('tsx', [...styles(withNeeds([PAGE], components)).map(file => `import './${name}/${file}'`), `import { ${page} } from './${name}/components/${page}'`]),
    'In the drawings it stands right in the body. An element between the two, such as the one that React draws in, lays it out the same with `display: contents`.',
    ...(hasParts ? ['### In another framework', 'Carry over the markup and styles in `parts/`. There `{name}` stands for the attribute of that name, `{name=words}` has the words for when there is none, and `asset:` is for a picture in `pictures/`.'] : []),
  ]
}
