// The tree of a source, as parse5 reads it.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'

/** Every node, each before the ones inside it. Some pages nest deeper than a function can call itself. */
export function* nodesOf(root: Tree.Node): Generator<Tree.Node> {
  const left: Tree.Node[] = [root]
  for (let node = left.pop(); node; node = left.pop()) {
    yield node
    if ('childNodes' in node) for (let i = node.childNodes.length; i--;) left.push(node.childNodes[i]!)
    if ('content' in node) left.push(node.content)
  }
}
