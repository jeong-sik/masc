/**
 * @generated SignedSource<<dc0d718cf636834187a0d01674c8e6f2>>
 * @relayHash d973f267fa0f9c1e1bc0b46e4dc78274
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID f1439f5872f740c2392ad28536980984895752ba7f172a51617813ceb078ff4b

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type EfficiencyTabCacheStatsQuery$variables = Record<PropertyKey, never>;
export type EfficiencyTabCacheStatsQuery$data = {
  readonly cacheStats: {
    readonly " $fragmentSpreads": FragmentRefs<"EfficiencyTabCacheStats_stats">;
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
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "EfficiencyTabCacheStatsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "DashboardCacheStats",
        "kind": "LinkedField",
        "name": "cacheStats",
        "plural": false,
        "selections": [
          {
            "args": null,
            "kind": "FragmentSpread",
            "name": "EfficiencyTabCacheStats_stats"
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
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "EfficiencyTabCacheStatsQuery",
    "selections": [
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
              },
              {
                "kind": "TypeDiscriminator",
                "abstractKey": "__isDashboardCacheEntry"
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
    "cacheID": "d973f267fa0f9c1e1bc0b46e4dc78274",
    "id": "f1439f5872f740c2392ad28536980984895752ba7f172a51617813ceb078ff4b",
    "metadata": {},
    "name": "EfficiencyTabCacheStatsQuery",
    "operationKind": "query",
    "text": "query EfficiencyTabCacheStatsQuery {\n  cacheStats {\n    ...EfficiencyTabCacheStats_stats\n  }\n}\n\nfragment EfficiencyTabCacheEntryRow_entry on DashboardCacheEntry {\n  __isDashboardCacheEntry: __typename\n  __typename\n  ... on DashboardCacheReadyEntry {\n    key\n    state\n    ttlRemainingMs\n    staleRemainingMs\n  }\n  ... on DashboardCacheComputingEntry {\n    key\n    computingForMs\n    hasStaleFallback\n  }\n}\n\nfragment EfficiencyTabCacheStats_stats on DashboardCacheStats {\n  entries\n  fresh\n  stale\n  expired\n  computing\n  maxEntries\n  hitsTotal\n  missesTotal\n  hitRatio\n  timeoutCircuitOpen\n  timeoutCircuitTracked\n  entriesTruncatedTo\n  entryDetails {\n    __typename\n    ... on DashboardCacheReadyEntry {\n      key\n    }\n    ... on DashboardCacheComputingEntry {\n      key\n    }\n    ...EfficiencyTabCacheEntryRow_entry\n  }\n}\n"
  }
};
})();

(node as any).hash = "c2325b27b0406e13b070b9263bcfe516";

export default node;
