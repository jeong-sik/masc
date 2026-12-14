/**
 * @generated SignedSource<<a7c3e0c2e547fb13170d364176e711fd>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type WikiSearchTier = "EVERY_TERM" | "WHOLE_QUERY" | "%future added value";
export type WikiSource = "DIRECT_EXPERIENCE" | "EXPERIMENT" | "OBSERVATION" | "RESEARCH" | "%future added value";
export type WikiTabSearchQuery$variables = {
  limit?: number | null | undefined;
  query: string;
};
export type WikiTabSearchQuery$data = {
  readonly wikiSearch: {
    readonly limit: number;
    readonly query: string;
    readonly results: ReadonlyArray<{
      readonly matchTier: WikiSearchTier;
      readonly revision: number;
      readonly score: number;
      readonly slug: string;
      readonly snippets: ReadonlyArray<{
        readonly line: number;
        readonly text: string;
      }>;
      readonly source: WikiSource;
      readonly summary: string;
      readonly tags: ReadonlyArray<string>;
      readonly title: string;
      readonly updated: string;
    }>;
  };
};
export type WikiTabSearchQuery = {
  response: WikiTabSearchQuery$data;
  variables: WikiTabSearchQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "limit"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "query"
},
v2 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "limit",
        "variableName": "limit"
      },
      {
        "kind": "Variable",
        "name": "query",
        "variableName": "query"
      }
    ],
    "concreteType": "WikiSearch",
    "kind": "LinkedField",
    "name": "wikiSearch",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "query",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "limit",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WikiSearchHit",
        "kind": "LinkedField",
        "name": "results",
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
            "name": "source",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "updated",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "revision",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "tags",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "score",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "matchTier",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "WikiSearchSnippet",
            "kind": "LinkedField",
            "name": "snippets",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "line",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "text",
                "storageKey": null
              }
            ],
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
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "WikiTabSearchQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "WikiTabSearchQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "fe2a0767d369c1651785b86acf8dfade",
    "id": null,
    "metadata": {},
    "name": "WikiTabSearchQuery",
    "operationKind": "query",
    "text": "query WikiTabSearchQuery(\n  $query: String!\n  $limit: Int\n) {\n  wikiSearch(query: $query, limit: $limit) {\n    query\n    limit\n    results {\n      slug\n      title\n      summary\n      source\n      updated\n      revision\n      tags\n      score\n      matchTier\n      snippets {\n        line\n        text\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "e252e7b8e58aa102fe525c6ebd036eb6";

export default node;
