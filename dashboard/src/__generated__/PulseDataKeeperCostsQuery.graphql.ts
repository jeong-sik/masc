/**
 * @generated SignedSource<<3beee84b2a0b32ff070463bdcf8d1871>>
 * @relayHash 15bf846191551c86e47166a8d1d9a55f
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 4e69b2650a007c033727f5ca31a07ae13d3555b47efbae183951d277994f0145

import { ConcreteRequest } from 'relay-runtime';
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
    "cacheID": "15bf846191551c86e47166a8d1d9a55f",
    "id": "4e69b2650a007c033727f5ca31a07ae13d3555b47efbae183951d277994f0145",
    "metadata": {},
    "name": "PulseDataKeeperCostsQuery",
    "operationKind": "query",
    "text": "query PulseDataKeeperCostsQuery(\n  $windowMinutes: Int!\n) {\n  keeperCosts(windowMinutes: $windowMinutes) {\n    keepers {\n      keeperName\n      totalCostUsd\n      totalTokens\n      sampleCount\n      costSamples {\n        reported\n        unreported\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "9d98e41fa586f25150a4d31eb2a816a4";

export default node;
