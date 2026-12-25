/**
 * @generated SignedSource<<7ccab19ca00b9325678b2e57d77f105b>>
 * @relayHash aa249421461bbc2a067bba66c242a8b2
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 4160e86479ee933682078cb85933a58be498b1bc33529db575d4bf11a0531840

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
    "cacheID": "aa249421461bbc2a067bba66c242a8b2",
    "id": "4160e86479ee933682078cb85933a58be498b1bc33529db575d4bf11a0531840",
    "metadata": {},
    "name": "UsageKeepersCostsQuery",
    "operationKind": "query",
    "text": "query UsageKeepersCostsQuery(\n  $windowMinutes: Int!\n) {\n  keeperCosts(windowMinutes: $windowMinutes) {\n    keepers {\n      keeperName\n      recordsRead\n      sampleCount\n      totalTokens\n      totalCostUsd\n      cacheHitPct\n      p95LatencyMs\n      tokensSamples {\n        reported\n        unreported\n        unread\n      }\n      costSamples {\n        reported\n        unreported\n        unread\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "3cca4aeb2c504e9e18788e251dc150b9";

export default node;
