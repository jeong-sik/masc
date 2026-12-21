/**
 * @generated SignedSource<<c0669b81cdfb79c81a210e4084456d2f>>
 * @relayHash 80d19e8913f75667f27bf970ee553a57
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 469ee9591481dcbe33a43b5074b9c126a1dcbb0a20050f6429d7e45edf0567ac

import { ConcreteRequest } from 'relay-runtime';
export type CandleConfigurationState = "DISABLED" | "ENABLED" | "OFF" | "%future added value";
export type CandleEventKind = "CANDIDATES" | "CANDIDATES_FENCED" | "CANDIDATE_WINDOW_HELD" | "CANDIDATE_WINDOW_RELEASED" | "EQUIPPED" | "GIFTED" | "GIFTED_ITEM" | "GRANTED" | "HALF_LIFE_SET" | "PAID" | "PAYOUT_FAILED" | "PAYOUT_OWED" | "PURCHASED" | "SNAPSHOT" | "UNATTRIBUTED" | "%future added value";
export type CandleHalfLifeMode = "DECAY" | "OFF" | "%future added value";
export type CandleLedgerState = "MISSING" | "PRESENT" | "%future added value";
export type CandlePricingMode = "DISABLED" | "FIXED" | "OFF" | "SUPPLY_SCALED" | "%future added value";
export type KeeperCandleLedgerQuery$variables = {
  keeper?: string | null | undefined;
  limit?: number | null | undefined;
};
export type KeeperCandleLedgerQuery$data = {
  readonly candleLedger: {
    readonly __typename: "CandleLedgerReady";
    readonly balanceError: string | null | undefined;
    readonly balances: ReadonlyArray<{
      readonly balanceMilli: string;
      readonly decayedMilli: string;
      readonly keeper: string;
      readonly lastEventUnix: number | null | undefined;
      readonly ownedItems: ReadonlyArray<string>;
    }>;
    readonly ledgerState: CandleLedgerState;
    readonly policy: {
      readonly configuration: CandleConfigurationState;
      readonly disabledReason: string | null | undefined;
      readonly halfLife: {
        readonly halfLifeHours: number | null | undefined;
        readonly mode: CandleHalfLifeMode;
      };
      readonly pricingMode: CandlePricingMode;
    };
    readonly recentEvents: ReadonlyArray<{
      readonly amountMilli: string | null | undefined;
      readonly atRfc3339: string;
      readonly atUnix: number;
      readonly choice: string | null | undefined;
      readonly equipped: boolean | null | undefined;
      readonly goalId: string | null | undefined;
      readonly item: string | null | undefined;
      readonly kind: CandleEventKind;
      readonly reason: string | null | undefined;
      readonly seq: number;
      readonly slot: string | null | undefined;
    }>;
    readonly supply: {
      readonly burnedMilli: string;
      readonly circulatingMilli: string;
      readonly issuedMilli: string;
    };
    readonly totalEvents: number;
  } | {
    readonly __typename: "CandleLedgerUnavailable";
    readonly reason: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type KeeperCandleLedgerQuery = {
  response: KeeperCandleLedgerQuery$data;
  variables: KeeperCandleLedgerQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "limit"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      },
      {
        "kind": "Variable",
        "name": "limit",
        "variableName": "limit"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "candleLedger",
    "plural": false,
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
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "ledgerState",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalEvents",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "balanceError",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "CandlePolicy",
            "kind": "LinkedField",
            "name": "policy",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "configuration",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "disabledReason",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "pricingMode",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "CandleHalfLife",
                "kind": "LinkedField",
                "name": "halfLife",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "mode",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "halfLifeHours",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "CandleSupply",
            "kind": "LinkedField",
            "name": "supply",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "issuedMilli",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "burnedMilli",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "circulatingMilli",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "CandleBalanceRow",
            "kind": "LinkedField",
            "name": "balances",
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
                "name": "balanceMilli",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "decayedMilli",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lastEventUnix",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "ownedItems",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "CandleEvent",
            "kind": "LinkedField",
            "name": "recentEvents",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "seq",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "atUnix",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "atRfc3339",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "kind",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "item",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "slot",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "choice",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "equipped",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "goalId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "amountMilli",
                "storageKey": null
              },
              (v1/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "type": "CandleLedgerReady",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/)
        ],
        "type": "CandleLedgerUnavailable",
        "abstractKey": null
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
    "name": "KeeperCandleLedgerQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperCandleLedgerQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "80d19e8913f75667f27bf970ee553a57",
    "id": "469ee9591481dcbe33a43b5074b9c126a1dcbb0a20050f6429d7e45edf0567ac",
    "metadata": {},
    "name": "KeeperCandleLedgerQuery",
    "operationKind": "query",
    "text": "query KeeperCandleLedgerQuery(\n  $keeper: String\n  $limit: Int\n) {\n  candleLedger(keeper: $keeper, limit: $limit) {\n    __typename\n    ... on CandleLedgerReady {\n      ledgerState\n      totalEvents\n      balanceError\n      policy {\n        configuration\n        disabledReason\n        pricingMode\n        halfLife {\n          mode\n          halfLifeHours\n        }\n      }\n      supply {\n        issuedMilli\n        burnedMilli\n        circulatingMilli\n      }\n      balances {\n        keeper\n        balanceMilli\n        decayedMilli\n        lastEventUnix\n        ownedItems\n      }\n      recentEvents {\n        seq\n        atUnix\n        atRfc3339\n        kind\n        item\n        slot\n        choice\n        equipped\n        goalId\n        amountMilli\n        reason\n      }\n    }\n    ... on CandleLedgerUnavailable {\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "2d7393052a1ee1fbb3a6c97a4fbb94e9";

export default node;
