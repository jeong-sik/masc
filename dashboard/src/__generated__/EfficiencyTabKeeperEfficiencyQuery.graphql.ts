/**
 * @generated SignedSource<<10b9d5f880c464b43966e312b052378f>>
 * @relayHash e901e78aef9ddfe7360da9412b8de04c
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 1de6f1479b508b3dfff0a4b4ca6737f3aa19844b14fca58e71dcf16ba18c53e3

import { ConcreteRequest } from 'relay-runtime';
export type EfficiencyTabKeeperEfficiencyQuery$variables = Record<PropertyKey, never>;
export type EfficiencyTabKeeperEfficiencyQuery$data = {
  readonly keeperEfficiency: {
    readonly daysCovered: number;
    readonly fleet: {
      readonly callsPerTurn: number;
      readonly costComplete: boolean;
      readonly costUsdPerTurn: number;
      readonly inputTokensPerTurn: number;
      readonly outputTokensPerTurn: number;
      readonly toolSPerTurn: number;
      readonly turnsTotal: number;
    };
    readonly generatedAt: number;
    readonly keepers: ReadonlyArray<{
      readonly cacheHitPct: number | null | undefined;
      readonly cachePairedInputTokens: number;
      readonly cachePairedReadTokens: number;
      readonly cacheReadTokens: number | null | undefined;
      readonly calls: number;
      readonly costComplete: boolean;
      readonly costUsd: number;
      readonly deferred: number;
      readonly failed: number;
      readonly inputTokens: number;
      readonly keeper: string;
      readonly outputTokens: number;
      readonly toolMs: number;
      readonly turns: number;
    }>;
    readonly month: string;
  };
};
export type EfficiencyTabKeeperEfficiencyQuery = {
  response: EfficiencyTabKeeperEfficiencyQuery$data;
  variables: EfficiencyTabKeeperEfficiencyQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "costComplete",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "KeeperEfficiencyMonth",
    "kind": "LinkedField",
    "name": "keeperEfficiency",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "month",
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
        "kind": "ScalarField",
        "name": "daysCovered",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperEfficiencyFleet",
        "kind": "LinkedField",
        "name": "fleet",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "turnsTotal",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "callsPerTurn",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "toolSPerTurn",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "outputTokensPerTurn",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "inputTokensPerTurn",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "costUsdPerTurn",
            "storageKey": null
          },
          (v0/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperEfficiencyRow",
        "kind": "LinkedField",
        "name": "keepers",
        "plural": true,
        "selections": [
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
            "name": "turns",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "inputTokens",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "outputTokens",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "cacheReadTokens",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "cachePairedReadTokens",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "cachePairedInputTokens",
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
            "name": "costUsd",
            "storageKey": null
          },
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "calls",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "failed",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "deferred",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "toolMs",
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "EfficiencyTabKeeperEfficiencyQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "EfficiencyTabKeeperEfficiencyQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "e901e78aef9ddfe7360da9412b8de04c",
    "id": "1de6f1479b508b3dfff0a4b4ca6737f3aa19844b14fca58e71dcf16ba18c53e3",
    "metadata": {},
    "name": "EfficiencyTabKeeperEfficiencyQuery",
    "operationKind": "query",
    "text": "query EfficiencyTabKeeperEfficiencyQuery {\n  keeperEfficiency {\n    month\n    generatedAt\n    daysCovered\n    fleet {\n      turnsTotal\n      callsPerTurn\n      toolSPerTurn\n      outputTokensPerTurn\n      inputTokensPerTurn\n      costUsdPerTurn\n      costComplete\n    }\n    keepers {\n      keeper\n      turns\n      inputTokens\n      outputTokens\n      cacheReadTokens\n      cachePairedReadTokens\n      cachePairedInputTokens\n      cacheHitPct\n      costUsd\n      costComplete\n      calls\n      failed\n      deferred\n      toolMs\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "f2b1652cd11526d30d18d330906e113a";

export default node;
