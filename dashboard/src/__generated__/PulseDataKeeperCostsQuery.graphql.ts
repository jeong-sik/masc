/**
 * @generated SignedSource<<78fdf4f46a409c59d09c81516f5ff144>>
 * @relayHash c88ef11980b83450390af07aa8a95a94
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 4b0614965254f9d0c4eccb28cc2f9098b8e26dec8afc74b0d7e5e622e5762f46

import { ConcreteRequest } from 'relay-runtime';
export type KeeperCostRecordsRead = "COMPLETE" | "FAILED" | "PARTIAL" | "%future added value";
export type PulseDataKeeperCostsQuery$variables = {
  windowMinutes: number;
};
export type PulseDataKeeperCostsQuery$data = {
  readonly keeperCosts: {
    readonly keepers: ReadonlyArray<{
      readonly costSamples: {
        readonly reported: number;
        readonly unreported: number;
      };
      readonly keeperName: string;
      readonly recordsRead: KeeperCostRecordsRead;
      readonly sampleCount: number;
      readonly totalCostUsd: number | null | undefined;
      readonly totalTokens: number | null | undefined;
    }>;
  };
};
export type PulseDataKeeperCostsQuery = {
  response: PulseDataKeeperCostsQuery$data;
  variables: PulseDataKeeperCostsQuery$variables;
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
            "name": "totalCostUsd",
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
            "name": "sampleCount",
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
    "name": "PulseDataKeeperCostsQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PulseDataKeeperCostsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "c88ef11980b83450390af07aa8a95a94",
    "id": "4b0614965254f9d0c4eccb28cc2f9098b8e26dec8afc74b0d7e5e622e5762f46",
    "metadata": {},
    "name": "PulseDataKeeperCostsQuery",
    "operationKind": "query",
    "text": "query PulseDataKeeperCostsQuery(\n  $windowMinutes: Int!\n) {\n  keeperCosts(windowMinutes: $windowMinutes) {\n    keepers {\n      keeperName\n      recordsRead\n      totalCostUsd\n      totalTokens\n      sampleCount\n      costSamples {\n        reported\n        unreported\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "56a497d739ecd7654503c1ecb0caaf9f";

export default node;
