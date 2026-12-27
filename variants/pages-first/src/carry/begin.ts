// How somebody begins to build with a design: what to open first, and the lines
// that load it in a page or in a site of React. DESIGN.md has it before the rest.
import { picture } from '../compose.ts'
import { few } from '../few.ts'
import { type Flow, sayFlow } from '../leads.ts'
import { attributeOf, isElement, nodesOf, partOf, written } from '../tree.ts'
import { type Component, type Components, pagesAmong, partAt, stylesOf, withNeeds } from './components/part.ts'

/** Lines of code. The fence is longer than any inside. */
function fenced(language: string, lines: readonly string[]): string {
  const text = lines.join('\n'), fence = '`'.repeat(Math.max(2, ...[...text.matchAll(/`+/g)].map(m => m[0].length)) + 1)
  return `${fence}${language}\n${text}\n${fence}`
}

/** A longer one says less than sheet.html does. */
const LONGEST_EXAMPLE = 400
/** The shortest use of a part in the page that a page without a framework can have as well, and what it needs. */
function exampleIn(components: Components, address: Begins['address']): { readonly markup: string; readonly needs: readonly Component[] } | undefined {
  return pagesAmong(components).flatMap(({ tree }) => [...nodesOf(tree)]).flatMap(node => {
    // One that says a slot stands in another part.
    if (!isElement(node) || !partAt(components, node) || attributeOf(node, 'slot') !== undefined) return []
    const alone = partOf(''), needs = withNeeds([...nodesOf(node)].flatMap(n => partAt(components, n)?.name ?? []), components)
    alone.childNodes = [node]
    // The tree is still that of the page, so a copy gets the addresses.
    const own = partOf(written(alone))
    picture(own, address)
    const markup = written(own)
    return markup.length <= LONGEST_EXAMPLE && needs.every(c => c.element) ? [{ markup, needs }] : []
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
  /** Where its pages lead, by their names. Empty for a page without one. */
  readonly flow: Flow
  readonly files: ReadonlySet<string>
  /** Where a picture lies for a page beside the folder. */
  readonly address: (picture: string) => string | undefined
}

/** What to open, and what to press from there. */
function toSee(flow: Flow): string {
  const [first = 'page', ...more] = flow.keys(), way = sayFlow(flow), file = (page: string) => `\`${page}.html\``
  if (!more.length) return `Open ${file(first)} to see it. It has everything inside.`
  return `Open ${file(first)}, the first of ${flow.size} pages. Each has everything inside. ${way ? `Links lead to the files beside it, and this is the way through them: ${way}.` : `The others are ${few(more.map(file))}.`}`
}

export function beginning({ name, foundation, components, called, flow, files, address }: Begins): string[] {
  const pages = pagesAmong(components), parts = [...components.values()].filter(c => !c.isPage), example = exampleIn(components, address), wears = `data-wear="${foundation}"`
  const loads = (file: string) => `<link rel="stylesheet" href="${name}/${file}">`, runs = (part: Component) => `<script src="${name}/components/${part.name}.js" defer></script>`, imports = (file: string) => `import './${name}/${file}'`
  /** A part that stands alone in a site has a sheet that keeps to it, where there can be one. */
  const styles = (needs: readonly Component[], isAlone: boolean) => [
    ...['ground.css', 'foundation.css', 'fonts.css'].filter(file => files.has(file)),
    ...new Set(needs.flatMap(c => { const scoped = `components/${c.name}.scoped.css`; return c.css ? [isAlone && files.has(scoped) ? scoped : stylesOf(c, called)] : [] })),
  ]
  const worn = foundation ? ` A page that loads its styles wears the design as a whole. Where an element has \`${wears}\`, only that one does, with the paper, ink and text of the page, and the site around it stays as it was.` : ''
  const elsewhere = parts.length ? ['### In another framework', 'Carry over the markup and styles in `parts/`. There `{name}` stands for the attribute of that name, `{name=words}` has the words for when there is none, and `asset:` is for a picture in `pictures/`.'] : []
  if (!pages.length) {
    const elements = parts.filter(c => c.element)
    return [
      '## How to begin',
      `Nobody has written a page yet. Open \`specimen.html\` to see what is decided. It has everything inside. To build with it, put this folder beside your pages. Lines break by the language of a page, so give yours the \`lang\` that \`specimen.html\` has.${worn}`,
      '### Without a framework',
      'A page of your own begins like this:',
      fenced('html', [...styles(elements, true).map(loads), ...elements.map(runs)]),
      '### In React 19',
      `${parts.length ? 'Each part is a component. ' : ''}The style sheets are loaded once, where the site begins, in this order:`,
      fenced('tsx', styles(parts, true).map(imports)),
      ...elsewhere,
    ]
  }
  const several = flow.size > 1, inReact = ({ name }: Component) => called.get(name) ?? name, [first] = pages, page = first ? inReact(first) : '', shows = several ? pages.find(c => c.needs.size) : first
  return [
    '## How to begin',
    `${toSee(flow)} To build with it, put this folder beside your pages. Lines break by the language of a page, so give yours the \`lang\` that \`sheet.html\` has.${worn}`,
    '### Without a framework',
    `Begin with \`sheet.html\`, ${several ? 'all pages as they were written, one below the other,' : 'the page as it was written,'} with the files beside it.${several ? ' What stands outside of the pages is there once and belongs on every one.' : ''} A rule in its head lets it load those files and nothing else, so take that out when the site needs more.${example ? ' A part goes into a page of your own like this:' : ''}`,
    ...(example ? [fenced('html', [
      ...styles(example.needs, true).map(loads),
      ...example.needs.map(runs),
      '', ...(foundation ? [`<div ${wears}>`, example.markup, '</div>'] : [example.markup]),
    ])] : []),
    '### In React 19',
    `${several ? 'Each page' : 'The page'} is a component${parts.length ? ', and so is each part' : ''}.${parts.length && shows ? ` \`components/${inReact(shows)}.tsx\` shows ${several ? 'some of ' : ''}them in use.` : ''} The style sheets are loaded once, where the site begins, in this order:`,
    fenced('tsx', [...styles(withNeeds(pages.map(c => c.name), components), false).map(imports), `import { ${page} } from './${name}/components/${page}'`]),
    `In the drawings ${several ? 'a page' : 'it'} stands right in the body. An element between the two, such as the one that React draws in, lays it out the same with \`display: contents\`.`,
    ...(several ? ['What stands outside of the pages, such as a header, is in each of these components. A site that has it once takes it out of them. Where a link or a form leads to is the name of a file here, so give it the address in your site.'] : []),
    ...elsewhere,
  ]
}
