/**
 * @generated SignedSource<<e449939a76a7822c3119d9ae38e5b87a>>
 * @relayHash 36658ee64dfae87f5e8cbce7360bdc3e
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 4585109f1006703c26841c01b17072ca6640296f2447ba710b0f7916be400a6e

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type MergedActivitySource = "CONNECTOR" | "FORK_WALK" | "HITL" | "PATCHBAY_ADDON" | "SYSTEM_LOG" | "%future added value";
export type MergedActivityRelayQuery$variables = {
  first: number;
  keeper?: string | null | undefined;
  search?: string | null | undefined;
  sources?: ReadonlyArray<MergedActivitySource> | null | undefined;
};
export type MergedActivityRelayQuery$data = {
  readonly " $fragmentSpreads": FragmentRefs<"MergedActivityRelay_query">;
};
export type MergedActivityRelayQuery = {
  response: MergedActivityRelayQuery$data;
  variables: MergedActivityRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "first"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keeper"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "search"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "sources"
},
v4 = [
  {
    "kind": "Variable",
    "name": "first",
    "variableName": "first"
  },
  {
    "kind": "Variable",
    "name": "keeper",
    "variableName": "keeper"
  },
  {
    "kind": "Variable",
    "name": "search",
    "variableName": "search"
  },
  {
    "kind": "Variable",
    "name": "sources",
    "variableName": "sources"
  }
],
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "source",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "MergedActivityRelayQuery",
    "selections": [
      {
        "args": (v4/*:: as any*/),
        "kind": "FragmentSpread",
        "name": "MergedActivityRelay_query"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v3/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "MergedActivityRelayQuery",
    "selections": [
      {
        "alias": null,
        "args": (v4/*:: as any*/),
        "concreteType": "MergedActivityConnection",
        "kind": "LinkedField",
        "name": "mergedActivityConnection",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "generatedAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalLoaded",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "MergedActivityEdge",
            "kind": "LinkedField",
            "name": "edges",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "cursor",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "MergedActivityEntry",
                "kind": "LinkedField",
                "name": "node",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "entryId",
                    "storageKey": null
                  },
                  (v5/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "severity",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "observedAt",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "keeper",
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
                    "name": "detailCode",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "correlationId",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "routeHref",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "fieldsJson",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "__typename",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PageInfo",
            "kind": "LinkedField",
            "name": "pageInfo",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "hasNextPage",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "endCursor",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "MergedActivitySourceCount",
            "kind": "LinkedField",
            "name": "sourceCounts",
            "plural": true,
            "selections": [
              (v5/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "count",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "degradedSources",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": (v4/*:: as any*/),
        "filters": [
          "sources",
          "keeper",
          "search"
        ],
        "handle": "connection",
        "key": "MergedActivityRelay_mergedActivityConnection",
        "kind": "LinkedHandle",
        "name": "mergedActivityConnection"
      }
    ]
  },
  "params": {
    "cacheID": "36658ee64dfae87f5e8cbce7360bdc3e",
    "id": "4585109f1006703c26841c01b17072ca6640296f2447ba710b0f7916be400a6e",
    "metadata": {},
    "name": "MergedActivityRelayQuery",
    "operationKind": "query",
    "text": "query MergedActivityRelayQuery(\n  $first: Int!\n  $sources: [MergedActivitySource!]\n  $keeper: String\n  $search: String\n) {\n  ...MergedActivityRelay_query_2ViXD4\n}\n\nfragment MergedActivityRelay_query_2ViXD4 on Query {\n  mergedActivityConnection(first: $first, sources: $sources, keeper: $keeper, search: $search) {\n    generatedAt\n    totalLoaded\n    edges {\n      cursor\n      node {\n        entryId\n        source\n        severity\n        observedAt\n        keeper\n        title\n        detailCode\n        correlationId\n        routeHref\n        fieldsJson\n        __typename\n      }\n    }\n    pageInfo {\n      hasNextPage\n      endCursor\n    }\n    sourceCounts {\n      source\n      count\n    }\n    degradedSources\n  }\n}\n"
  }
};
})();

(node as any).hash = "47c48f136e02c4187b5026eb352a88be";

export default node;
