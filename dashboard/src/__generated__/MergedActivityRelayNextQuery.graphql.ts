/**
 * @generated SignedSource<<76844a1ec775637f04ed8f943a438eee>>
 * @relayHash eae34c5f816af13c45dd6fdc9226fa06
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID c21717b269f38504510b9178405432ceee51dc63733b47ebb1d600176ed742df

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type MergedActivitySource = "CONNECTOR" | "FORK_WALK" | "HITL" | "PATCHBAY_ADDON" | "SYSTEM_LOG" | "%future added value";
export type MergedActivityRelayNextQuery$variables = {
  after?: string | null | undefined;
  first: number;
  keeper?: string | null | undefined;
  search?: string | null | undefined;
  sources?: ReadonlyArray<MergedActivitySource> | null | undefined;
};
export type MergedActivityRelayNextQuery$data = {
  readonly " $fragmentSpreads": FragmentRefs<"MergedActivityRelay_query">;
};
export type MergedActivityRelayNextQuery = {
  response: MergedActivityRelayNextQuery$data;
  variables: MergedActivityRelayNextQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "after"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "first"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "search"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "sources"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "after",
    "variableName": "after"
  },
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
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "source",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "MergedActivityRelayNextQuery",
    "selections": [
      {
        "args": (v1/*:: as any*/),
        "kind": "FragmentSpread",
        "name": "MergedActivityRelay_query"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "MergedActivityRelayNextQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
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
                  (v2/*:: as any*/),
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
              (v2/*:: as any*/),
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
        "args": (v1/*:: as any*/),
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
    "cacheID": "eae34c5f816af13c45dd6fdc9226fa06",
    "id": "c21717b269f38504510b9178405432ceee51dc63733b47ebb1d600176ed742df",
    "metadata": {},
    "name": "MergedActivityRelayNextQuery",
    "operationKind": "query",
    "text": "query MergedActivityRelayNextQuery(\n  $after: String\n  $first: Int!\n  $keeper: String\n  $search: String\n  $sources: [MergedActivitySource!]\n) {\n  ...MergedActivityRelay_query_2cQShU\n}\n\nfragment MergedActivityRelay_query_2cQShU on Query {\n  mergedActivityConnection(first: $first, after: $after, sources: $sources, keeper: $keeper, search: $search) {\n    generatedAt\n    totalLoaded\n    edges {\n      cursor\n      node {\n        entryId\n        source\n        severity\n        observedAt\n        keeper\n        title\n        detailCode\n        correlationId\n        routeHref\n        fieldsJson\n        __typename\n      }\n    }\n    pageInfo {\n      hasNextPage\n      endCursor\n    }\n    sourceCounts {\n      source\n      count\n    }\n    degradedSources\n  }\n}\n"
  }
};
})();

(node as any).hash = "7963a893bed1ab05b0aabaa1da23dd7c";

export default node;
