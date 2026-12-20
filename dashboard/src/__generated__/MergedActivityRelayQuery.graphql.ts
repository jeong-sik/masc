/**
 * @generated SignedSource<<788ccf6555ee7e7d8e1dea551bd31fae>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type MergedActivitySeverity = "DEBUG" | "ERROR" | "INFO" | "WARN" | "%future added value";
export type MergedActivitySource = "CONNECTOR" | "FORK_WALK" | "HITL" | "PATCHBAY_ADDON" | "SYSTEM_LOG" | "%future added value";
export type MergedActivityRelayQuery$variables = {
  after?: string | null | undefined;
  first?: number | null | undefined;
  keeper?: string | null | undefined;
  search?: string | null | undefined;
  sources?: ReadonlyArray<MergedActivitySource> | null | undefined;
};
export type MergedActivityRelayQuery$data = {
  readonly mergedActivityConnection: {
    readonly degradedSources: ReadonlyArray<string>;
    readonly edges: ReadonlyArray<{
      readonly cursor: string;
      readonly node: {
        readonly correlationId: string | null | undefined;
        readonly detailCode: string | null | undefined;
        readonly entryId: string;
        readonly fieldsJson: string;
        readonly keeper: string | null | undefined;
        readonly observedAt: number;
        readonly routeHref: string | null | undefined;
        readonly severity: MergedActivitySeverity;
        readonly source: MergedActivitySource;
        readonly title: string;
      };
    }>;
    readonly generatedAt: number;
    readonly pageInfo: {
      readonly endCursor: string | null | undefined;
      readonly hasNextPage: boolean;
    };
    readonly sourceCounts: ReadonlyArray<{
      readonly count: number;
      readonly source: MergedActivitySource;
    }>;
    readonly totalLoaded: number;
  };
};
export type MergedActivityRelayQuery = {
  response: MergedActivityRelayQuery$data;
  variables: MergedActivityRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "after"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "first"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keeper"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "search"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "sources"
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "source",
  "storageKey": null
},
v6 = [
  {
    "alias": null,
    "args": [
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
        "concreteType": "MergedActivityPageInfo",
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
  }
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/),
      (v4/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "MergedActivityRelayQuery",
    "selections": (v6/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/),
      (v4/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "MergedActivityRelayQuery",
    "selections": (v6/*:: as any*/)
  },
  "params": {
    "cacheID": "a214273b454d35fe93437db957d905a7",
    "id": null,
    "metadata": {},
    "name": "MergedActivityRelayQuery",
    "operationKind": "query",
    "text": "query MergedActivityRelayQuery(\n  $first: Int\n  $after: String\n  $sources: [MergedActivitySource!]\n  $keeper: String\n  $search: String\n) {\n  mergedActivityConnection(first: $first, after: $after, sources: $sources, keeper: $keeper, search: $search) {\n    generatedAt\n    totalLoaded\n    edges {\n      cursor\n      node {\n        entryId\n        source\n        severity\n        observedAt\n        keeper\n        title\n        detailCode\n        correlationId\n        routeHref\n        fieldsJson\n      }\n    }\n    pageInfo {\n      hasNextPage\n      endCursor\n    }\n    sourceCounts {\n      source\n      count\n    }\n    degradedSources\n  }\n}\n"
  }
};
})();

(node as any).hash = "3b836e6f6f7b867d9ad6eb310752cc06";

export default node;
