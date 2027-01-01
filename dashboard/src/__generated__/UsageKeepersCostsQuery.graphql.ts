/**
 * @generated SignedSource<<7628bf8366fa8a513f74d495f26106a3>>
 * @relayHash 6a91ca7f12ee8a6ef703dcd0692f0bec
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 2d4f6952fc66533eec9dae5778bdb22ed821fa596d11b123fd7996a0ea625f2d

import { ConcreteRequest } from 'relay-runtime';
export type KeeperCostRecordsRead = "COMPLETE" | "FAILED" | "PARTIAL" | "%future added value";
export type UsageKeepersCostsQuery$variables = {
  windowMinutes: number;
};
export type UsageKeepersCostsQuery$data = {
  readonly keeperCosts: {
    readonly keepers: ReadonlyArray<{
      readonly cacheHitPct: number | null | undefined;
      readonly costSamples: {
        readonly reported: number;
        readonly unread: number;
        readonly unreported: number;
      };
      readonly keeperName: string;
      readonly p95LatencyMs: number | null | undefined;
      readonly recordsRead: KeeperCostRecordsRead;
      readonly sampleCount: number;
      readonly tokensSamples: {
        readonly reported: number;
        readonly unread: number;
        readonly unreported: number;
      };
      readonly totalCostUsd: number | null | undefined;
      readonly totalTokens: number | null | undefined;
    }>;
    readonly windowMinutes: number;
  };
};
export type UsageKeepersCostsQuery = {
  response: UsageKeepersCostsQuery$data;
  variables: UsageKeepersCostsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "windowMinutes"
  }
],
v1 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reported",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "unreported",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "unread",
    "storageKey": null
  }
],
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
            "name": "recordsRead",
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
            "kind": "ScalarField",
            "name": "cacheHitPct",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "p95LatencyMs",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperCostSampleCounts",
            "kind": "LinkedField",
            "name": "tokensSamples",
            "plural": false,
            "selections": (v1/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperCostSampleCounts",
            "kind": "LinkedField",
            "name": "costSamples",
            "plural": false,
            "selections": (v1/*:: as any*/),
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
    "name": "UsageKeepersCostsQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "UsageKeepersCostsQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "6a91ca7f12ee8a6ef703dcd0692f0bec",
    "id": "2d4f6952fc66533eec9dae5778bdb22ed821fa596d11b123fd7996a0ea625f2d",
    "metadata": {},
    "name": "UsageKeepersCostsQuery",
    "operationKind": "query",
    "text": "query UsageKeepersCostsQuery(\n  $windowMinutes: Int!\n) {\n  keeperCosts(windowMinutes: $windowMinutes) {\n    windowMinutes\n    keepers {\n      keeperName\n      recordsRead\n      sampleCount\n      totalTokens\n      totalCostUsd\n      cacheHitPct\n      p95LatencyMs\n      tokensSamples {\n        reported\n        unreported\n        unread\n      }\n      costSamples {\n        reported\n        unreported\n        unread\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "eecb3830534968f4ef920e101b884b9a";

export default node;
