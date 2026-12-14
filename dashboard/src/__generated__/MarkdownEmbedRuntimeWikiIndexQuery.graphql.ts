/**
 * @generated SignedSource<<00f85bb9b99eb806084a2dba3091559e>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type MarkdownEmbedRuntimeWikiIndexQuery$variables = Record<PropertyKey, never>;
export type MarkdownEmbedRuntimeWikiIndexQuery$data = {
  readonly wikiIndex: {
    readonly pages: ReadonlyArray<{
      readonly revision: number;
      readonly slug: string;
      readonly summary: string;
      readonly title: string;
    }>;
  };
};
export type MarkdownEmbedRuntimeWikiIndexQuery = {
  response: MarkdownEmbedRuntimeWikiIndexQuery$data;
  variables: MarkdownEmbedRuntimeWikiIndexQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "WikiIndex",
    "kind": "LinkedField",
    "name": "wikiIndex",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "WikiPageSummary",
        "kind": "LinkedField",
        "name": "pages",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "slug",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "title",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "summary",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "revision",
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "MarkdownEmbedRuntimeWikiIndexQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "MarkdownEmbedRuntimeWikiIndexQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "42a3f956418b889ab3a2ab822493c37c",
    "id": null,
    "metadata": {},
    "name": "MarkdownEmbedRuntimeWikiIndexQuery",
    "operationKind": "query",
    "text": "query MarkdownEmbedRuntimeWikiIndexQuery {\n  wikiIndex {\n    pages {\n      slug\n      title\n      summary\n      revision\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "15c92786226938a8d66706fa274f5500";

export default node;
