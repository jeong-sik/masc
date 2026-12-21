/**
 * @generated SignedSource<<f0dad2c33a5daba5ef062d6479a85c68>>
 * @relayHash d5cf8ebd963eb1d1b48c8f3fce8f9393
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 5ecf248baec7b90eaf619e03b2738e191c7c8d99f5f971d4a3da7e30fda39bcd

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type MarkdownEmbedRuntimeWikiPagesQuery$variables = {
  slugs: ReadonlyArray<string>;
};
export type MarkdownEmbedRuntimeWikiPagesQuery$data = {
  readonly wikiPages: ReadonlyArray<{
    readonly " $fragmentSpreads": FragmentRefs<"WikiEmbedCard_page">;
  } | null | undefined>;
};
export type MarkdownEmbedRuntimeWikiPagesQuery = {
  response: MarkdownEmbedRuntimeWikiPagesQuery$data;
  variables: MarkdownEmbedRuntimeWikiPagesQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "slugs"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "slugs",
    "variableName": "slugs"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "slug",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "summary",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "MarkdownEmbedRuntimeWikiPagesQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "WikiPage",
        "kind": "LinkedField",
        "name": "wikiPages",
        "plural": true,
        "selections": [
          {
            "kind": "InlineDataFragmentSpread",
            "name": "WikiEmbedCard_page",
            "selections": [
              (v2/*:: as any*/),
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/)
            ],
            "args": null,
            "argumentDefinitions": []
          }
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "MarkdownEmbedRuntimeWikiPagesQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "WikiPage",
        "kind": "LinkedField",
        "name": "wikiPages",
        "plural": true,
        "selections": [
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "id",
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "d5cf8ebd963eb1d1b48c8f3fce8f9393",
    "id": "5ecf248baec7b90eaf619e03b2738e191c7c8d99f5f971d4a3da7e30fda39bcd",
    "metadata": {},
    "name": "MarkdownEmbedRuntimeWikiPagesQuery",
    "operationKind": "query",
    "text": "query MarkdownEmbedRuntimeWikiPagesQuery(\n  $slugs: [String!]!\n) {\n  wikiPages(slugs: $slugs) {\n    ...WikiEmbedCard_page\n    id\n  }\n}\n\nfragment WikiEmbedCard_page on WikiPage {\n  slug\n  title\n  summary\n  revision\n}\n"
  }
};
})();

(node as any).hash = "098613e45ad4936e26ec3f49ee75b41b";

export default node;
