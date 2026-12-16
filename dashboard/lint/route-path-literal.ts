// oxlint has no no-restricted-syntax, so the route path rule is a JS plugin rule. The plugin API is
// ESLint's (create(context) returning node visitors), and oxlint loads this TypeScript file with
// Node's type stripping (Node 22.18 or later). JS plugins are alpha in oxlint 1.x.
//
// A route path is spelled in src/routes/paths.ts and nowhere else: a link takes it from ROUTE or a
// builder there. A string literal that starts with a route path, or a template literal whose first
// text starts with one, is reported. Tests keep their own spelling, which is how they pin the paths
// the code builds, so the config leaves them out.

const ROUTE_PATH = /^\/(account|infra|keepers|knowledge|pulse|runtime|settings|work)(\/|\?|#|$)/
const MESSAGE =
  'Take the route path from src/routes/paths.ts (ROUTE, keeperPath, entityPath) instead of spelling it here.'

type Node = { readonly type: string }
type Literal = Node & { readonly value: unknown }
type TemplateElement = Node & { readonly value: { readonly raw: string } }
type TemplateLiteral = Node & { readonly quasis: readonly TemplateElement[] }
type Context = { report(descriptor: { readonly node: Node; readonly message: string }): void }

const routePathLiteral = {
  create(context: Context) {
    return {
      Literal(node: Literal) {
        if (typeof node.value === 'string' && ROUTE_PATH.test(node.value)) {
          context.report({ node, message: MESSAGE })
        }
      },
      TemplateLiteral(node: TemplateLiteral) {
        const first = node.quasis[0]
        if (first !== undefined && ROUTE_PATH.test(first.value.raw)) {
          context.report({ node: first, message: MESSAGE })
        }
      },
    }
  },
}

export default {
  meta: { name: 'masc-dashboard' },
  rules: { 'route-path-literal': routePathLiteral },
}
