/**
 * @generated SignedSource<<5976d798f1c32082f9c6b631a150de6f>>
 * @relayHash 172fe40f6ca8c733d311bbd7efead3b5
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 357bf67439d5911b82c822bf23600afc24cd1972bbefd50668b900724cfbca10

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type WikiSearchQuery$variables = {
  limit?: number | null | undefined;
  query: string;
};
export type WikiSearchQuery$data = {
  readonly wikiSearch: {
    readonly " $fragmentSpreads": FragmentRefs<"WikiSearchResults_search">;
  };
};
export type WikiSearchQuery = {
  response: WikiSearchQuery$data;
  variables: WikiSearchQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": 30,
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
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "WikiSearchQuery",
    "selections": [
      {
        "alias": null,
        "args": (v2/*:: as any*/),
        "concreteType": "WikiSearch",
        "kind": "LinkedField",
        "name": "wikiSearch",
        "plural": false,
        "selections": [
          {
            "args": null,
            "kind": "FragmentSpread",
            "name": "WikiSearchResults_search"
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
    "name": "WikiSearchQuery",
    "selections": [
      {
        "alias": null,
        "args": (v2/*:: as any*/),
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
                "concreteType": "WikiPage",
                "kind": "LinkedField",
                "name": "page",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "id",
                    "storageKey": null
                  },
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
                  }
                ],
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
    ]
  },
  "params": {
    "cacheID": "172fe40f6ca8c733d311bbd7efead3b5",
    "id": "357bf67439d5911b82c822bf23600afc24cd1972bbefd50668b900724cfbca10",
    "metadata": {},
    "name": "WikiSearchQuery",
    "operationKind": "query",
    "text": "query WikiSearchQuery(\n  $query: String!\n  $limit: Int = 30\n) {\n  wikiSearch(query: $query, limit: $limit) {\n    ...WikiSearchResults_search\n  }\n}\n\nfragment WikiSearchResult_hit on WikiSearchHit {\n  page {\n    id\n    slug\n    title\n    summary\n    source\n    updated\n    revision\n    tags\n  }\n  score\n  matchTier\n  snippets {\n    line\n    text\n  }\n}\n\nfragment WikiSearchResults_search on WikiSearch {\n  query\n  limit\n  results {\n    ...WikiSearchResult_hit\n  }\n}\n"
  }
};
})();

(node as any).hash = "0a2c18032e1989d4418dd98f89ceb1e8";

export default node;
