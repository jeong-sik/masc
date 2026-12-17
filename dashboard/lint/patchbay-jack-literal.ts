// A JS plugin rule, as lint/route-path-literal.ts explains.
//
// A patchbay jack is `<module>.out.<port>` or `<module>.in.<port>`, and src/workspaces/lanes/patchbay-address.ts
// is the one file that writes and splits that text. A string or template literal that holds one of the two
// markers is a jack built or cut by hand, and is reported. Tests keep their own spelling, which is how they pin
// the text the code builds, so the config leaves them out.

const JACK_MARKER = /\.(in|out)\./
const MESSAGE =
  'Build a jack with outJack or inJack of src/workspaces/lanes/patchbay-address.ts, and split one with splitOutJack or splitInJack.'

type Node = { readonly type: string }
type Literal = Node & { readonly value: unknown }
type TemplateElement = Node & { readonly value: { readonly raw: string } }
type TemplateLiteral = Node & { readonly quasis: readonly TemplateElement[] }
type Context = { report(descriptor: { readonly node: Node; readonly message: string }): void }

const patchbayJackLiteral = {
  create(context: Context) {
    return {
      Literal(node: Literal) {
        if (typeof node.value === 'string' && JACK_MARKER.test(node.value)) {
          context.report({ node, message: MESSAGE })
        }
      },
      TemplateLiteral(node: TemplateLiteral) {
        for (const text of node.quasis) {
          if (JACK_MARKER.test(text.value.raw)) context.report({ node: text, message: MESSAGE })
        }
      },
    }
  },
}

export default {
  meta: { name: 'masc-dashboard-patchbay' },
  rules: { 'jack-literal': patchbayJackLiteral },
}
