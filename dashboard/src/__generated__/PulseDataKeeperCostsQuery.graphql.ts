/**
 * @generated SignedSource<<2c4fba9d075936ec393b790855946719>>
 * @relayHash ea6e4146ff730e25d96247c7738690aa
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 367ff5af906ff9e72797ef6b6b497a0d202721b03d5f3142956d561f012b79ee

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
        readonly unread: number;
        readonly unreported: number;
      };
      readonly keeperName: string;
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
    "name": "PulseDataKeeperCostsQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PulseDataKeeperCostsQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "ea6e4146ff730e25d96247c7738690aa",
    "id": "367ff5af906ff9e72797ef6b6b497a0d202721b03d5f3142956d561f012b79ee",
    "metadata": {},
    "name": "PulseDataKeeperCostsQuery",
    "operationKind": "query",
    "text": "query PulseDataKeeperCostsQuery(\n  $windowMinutes: Int!\n) {\n  keeperCosts(windowMinutes: $windowMinutes) {\n    windowMinutes\n    keepers {\n      keeperName\n      recordsRead\n      totalCostUsd\n      totalTokens\n      sampleCount\n      tokensSamples {\n        reported\n        unreported\n        unread\n      }\n      costSamples {\n        reported\n        unreported\n        unread\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "18fae167532fb114bb2f851985277874";

export default node;
