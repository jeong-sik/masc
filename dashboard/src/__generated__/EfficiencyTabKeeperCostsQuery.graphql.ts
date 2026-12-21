/**
 * @generated SignedSource<<198d22608f547a50458c1a4d367cad4f>>
 * @relayHash 726bddd3af120ff3653f0e50e3bc8cea
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID a770ed33829f77ae17868c96394a453f41e2bf6cdc3211f763aba383c77a8d25

import { ConcreteRequest } from 'relay-runtime';
export type EfficiencyTabKeeperCostsQuery$variables = {
  windowMinutes: number;
};
export type EfficiencyTabKeeperCostsQuery$data = {
  readonly keeperCosts: {
    readonly generatedAt: number;
    readonly keepers: ReadonlyArray<{
      readonly costSamples: {
        readonly reported: number;
        readonly unreported: number;
      };
      readonly keeperName: string;
      readonly p50LatencyMs: number | null | undefined;
      readonly p95LatencyMs: number | null | undefined;
      readonly sampleCount: number;
      readonly tokensSamples: {
        readonly reported: number;
      };
      readonly totalCostUsd: number | null | undefined;
      readonly totalInputTokens: number | null | undefined;
      readonly totalOutputTokens: number | null | undefined;
      readonly totalTokens: number | null | undefined;
    }>;
    readonly windowMinutes: number;
  };
};
export type EfficiencyTabKeeperCostsQuery = {
  response: EfficiencyTabKeeperCostsQuery$data;
  variables: EfficiencyTabKeeperCostsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "windowMinutes"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reported",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "windowMinutes",
        "variableName": "windowMinutes"
      }
    ],
    "concreteType": "KeeperCostWindow",
    "kind": "LinkedField",
    "name": "keeperCosts",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "windowMinutes",
        "storageKey": null
      },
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
        "concreteType": "KeeperCostRow",
        "kind": "LinkedField",
        "name": "keepers",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keeperName",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "sampleCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalTokens",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalCostUsd",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperCostSampleCounts",
            "kind": "LinkedField",
            "name": "tokensSamples",
            "plural": false,
            "selections": [
              (v1/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperCostSampleCounts",
            "kind": "LinkedField",
            "name": "costSamples",
            "plural": false,
            "selections": [
              (v1/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "unreported",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalInputTokens",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalOutputTokens",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "p50LatencyMs",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "p95LatencyMs",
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
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "EfficiencyTabKeeperCostsQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "EfficiencyTabKeeperCostsQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "726bddd3af120ff3653f0e50e3bc8cea",
    "id": "a770ed33829f77ae17868c96394a453f41e2bf6cdc3211f763aba383c77a8d25",
    "metadata": {},
    "name": "EfficiencyTabKeeperCostsQuery",
    "operationKind": "query",
    "text": "query EfficiencyTabKeeperCostsQuery(\n  $windowMinutes: Int!\n) {\n  keeperCosts(windowMinutes: $windowMinutes) {\n    windowMinutes\n    generatedAt\n    keepers {\n      keeperName\n      sampleCount\n      totalTokens\n      totalCostUsd\n      tokensSamples {\n        reported\n      }\n      costSamples {\n        reported\n        unreported\n      }\n      totalInputTokens\n      totalOutputTokens\n      p50LatencyMs\n      p95LatencyMs\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "6e561ae357769c2fc9e0bf5d87b4a3ec";

export default node;
