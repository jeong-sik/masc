/**
 * @generated SignedSource<<feceb6a3cd9a3593e2589fcb1ef0212f>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type DashboardCacheReadyState = "EXPIRED" | "FRESH" | "STALE" | "%future added value";
export type EfficiencyTabCacheStatsQuery$variables = Record<PropertyKey, never>;
export type EfficiencyTabCacheStatsQuery$data = {
  readonly cacheStats: {
    readonly computing: number;
    readonly entries: number;
    readonly entriesTruncatedTo: number;
    readonly entryDetails: ReadonlyArray<{
      readonly __typename: "DashboardCacheComputingEntry";
      readonly computingForMs: number;
      readonly hasStaleFallback: boolean;
      readonly key: string;
    } | {
      readonly __typename: "DashboardCacheReadyEntry";
      readonly key: string;
      readonly staleRemainingMs: number;
      readonly state: DashboardCacheReadyState;
      readonly ttlRemainingMs: number;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    }>;
    readonly expired: number;
    readonly fresh: number;
    readonly hitRatio: number;
    readonly hitsTotal: number;
    readonly maxEntries: number;
    readonly missesTotal: number;
    readonly stale: number;
    readonly timeoutCircuitOpen: number;
    readonly timeoutCircuitTracked: number;
  };
};
export type EfficiencyTabCacheStatsQuery = {
  response: EfficiencyTabCacheStatsQuery$data;
  variables: EfficiencyTabCacheStatsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "key",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "DashboardCacheStats",
    "kind": "LinkedField",
    "name": "cacheStats",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "entries",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "fresh",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "stale",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "expired",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "computing",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "maxEntries",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "hitsTotal",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "missesTotal",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "hitRatio",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "timeoutCircuitOpen",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "timeoutCircuitTracked",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "entriesTruncatedTo",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "entryDetails",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "__typename",
            "storageKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "state",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "ttlRemainingMs",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "staleRemainingMs",
                "storageKey": null
              }
            ],
            "type": "DashboardCacheReadyEntry",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "computingForMs",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "hasStaleFallback",
                "storageKey": null
              }
            ],
            "type": "DashboardCacheComputingEntry",
            "abstractKey": null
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
    "name": "EfficiencyTabCacheStatsQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "EfficiencyTabCacheStatsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "f59c36174385f5f9c6e49b1d45ca00f3",
    "id": null,
    "metadata": {},
    "name": "EfficiencyTabCacheStatsQuery",
    "operationKind": "query",
    "text": "query EfficiencyTabCacheStatsQuery {\n  cacheStats {\n    entries\n    fresh\n    stale\n    expired\n    computing\n    maxEntries\n    hitsTotal\n    missesTotal\n    hitRatio\n    timeoutCircuitOpen\n    timeoutCircuitTracked\n    entriesTruncatedTo\n    entryDetails {\n      __typename\n      ... on DashboardCacheReadyEntry {\n        key\n        state\n        ttlRemainingMs\n        staleRemainingMs\n      }\n      ... on DashboardCacheComputingEntry {\n        key\n        computingForMs\n        hasStaleFallback\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "776d268ceb6a2fe4b967450d3ca1c2ac";

export default node;
