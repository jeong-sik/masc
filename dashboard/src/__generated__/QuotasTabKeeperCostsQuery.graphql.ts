/**
 * @generated SignedSource<<7399cce285a88fb336ae2369ffffb42f>>
 * @relayHash 81ca0bca7aee83063ca7a1213a686008
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 1822b1315b785d57e5ae9718a3b515fb4229edd44dd170c8808c22c22d5fa092

import { ConcreteRequest } from 'relay-runtime';
export type KeeperCostRecordsRead = "COMPLETE" | "FAILED" | "PARTIAL" | "%future added value";
export type QuotasTabKeeperCostsQuery$variables = {
  windowMinutes: number;
};
export type QuotasTabKeeperCostsQuery$data = {
  readonly keeperCosts: {
    readonly generatedAt: number;
    readonly keepers: ReadonlyArray<{
      readonly costSamples: {
        readonly reported: number;
        readonly unreported: number;
      };
      readonly keeperName: string;
      readonly recordsRead: KeeperCostRecordsRead;
      readonly sampleCount: number;
      readonly tokensSamples: {
        readonly reported: number;
      };
      readonly totalCostUsd: number | null | undefined;
      readonly totalTokens: number | null | undefined;
    }>;
    readonly windowMinutes: number;
  };
};
export type QuotasTabKeeperCostsQuery = {
  response: QuotasTabKeeperCostsQuery$data;
  variables: QuotasTabKeeperCostsQuery$variables;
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
    "name": "QuotasTabKeeperCostsQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "QuotasTabKeeperCostsQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "81ca0bca7aee83063ca7a1213a686008",
    "id": "1822b1315b785d57e5ae9718a3b515fb4229edd44dd170c8808c22c22d5fa092",
    "metadata": {},
    "name": "QuotasTabKeeperCostsQuery",
    "operationKind": "query",
    "text": "query QuotasTabKeeperCostsQuery(\n  $windowMinutes: Int!\n) {\n  keeperCosts(windowMinutes: $windowMinutes) {\n    windowMinutes\n    generatedAt\n    keepers {\n      keeperName\n      recordsRead\n      sampleCount\n      totalTokens\n      totalCostUsd\n      tokensSamples {\n        reported\n      }\n      costSamples {\n        reported\n        unreported\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "2a759562b402bbbd42781be297a216d0";

export default node;
