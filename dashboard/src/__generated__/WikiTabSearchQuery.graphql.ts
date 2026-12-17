/**
 * @generated SignedSource<<e4baa5b4c941d3f40a4955fd8dcbc0f2>>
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
      readonly page: {
        readonly revision: number;
        readonly slug: string;
        readonly source: WikiSource;
        readonly summary: string;
        readonly tags: ReadonlyArray<string>;
        readonly title: string;
        readonly updated: string;
      };
      readonly score: number;
      readonly snippets: ReadonlyArray<{
        readonly line: number;
        readonly text: string;
      }>;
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
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "query",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "limit",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "slug",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "summary",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "source",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "updated",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "tags",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "score",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "matchTier",
  "storageKey": null
},
v14 = {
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
};
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "WikiTabSearchQuery",
    "selections": [
      {
        "alias": null,
        "args": (v2/*:: as any*/),
        "concreteType": "WikiSearch",
        "kind": "LinkedField",
        "name": "wikiSearch",
        "plural": false,
        "selections": [
          (v3/*:: as any*/),
          (v4/*:: as any*/),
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
                "concreteType": "WikiPage",
                "kind": "LinkedField",
                "name": "page",
                "plural": false,
                "selections": [
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/)
                ],
                "storageKey": null
              },
              (v12/*:: as any*/),
              (v13/*:: as any*/),
              (v14/*:: as any*/)
            ],
            "storageKey": null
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
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "WikiTabSearchQuery",
    "selections": [
      {
        "alias": null,
        "args": (v2/*:: as any*/),
        "concreteType": "WikiSearch",
        "kind": "LinkedField",
        "name": "wikiSearch",
        "plural": false,
        "selections": [
          (v3/*:: as any*/),
          (v4/*:: as any*/),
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
                "concreteType": "WikiPage",
                "kind": "LinkedField",
                "name": "page",
                "plural": false,
                "selections": [
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "id",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              (v12/*:: as any*/),
              (v13/*:: as any*/),
              (v14/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "867939ed01ea6894f505b35b9d4d6171",
    "id": null,
    "metadata": {},
    "name": "WikiTabSearchQuery",
    "operationKind": "query",
    "text": "query WikiTabSearchQuery(\n  $query: String!\n  $limit: Int\n) {\n  wikiSearch(query: $query, limit: $limit) {\n    query\n    limit\n    results {\n      page {\n        slug\n        title\n        summary\n        source\n        updated\n        revision\n        tags\n        id\n      }\n      score\n      matchTier\n      snippets {\n        line\n        text\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "8b4a69fb138c58693b59e391357fe32c";

export default node;
