/**
 * @generated SignedSource<<feaed70f55c9c3b8ffd371b1bae4239b>>
 * @relayHash f7c7c5282b3e66d5dece3dbeb209c18d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID a4fe31cc19684ee6af7aa565208b811c3689cbb64e17de715106dc679e5a65ea

import { ConcreteRequest } from 'relay-runtime';
export type CandleConfigurationState = "DISABLED" | "ENABLED" | "OFF" | "%future added value";
export type CandleDiagnosticKind = "CANDIDATE_WINDOW_HELD" | "UNATTRIBUTED" | "%future added value";
export type CandleEventKind = "CANDIDATES" | "CANDIDATES_FENCED" | "CANDIDATE_WINDOW_HELD" | "CANDIDATE_WINDOW_RELEASED" | "EQUIPPED" | "GIFTED" | "GIFTED_ITEM" | "GRANTED" | "HALF_LIFE_SET" | "PAID" | "PAYOUT_FAILED" | "PAYOUT_OWED" | "PURCHASED" | "SNAPSHOT" | "UNATTRIBUTED" | "%future added value";
export type CandleHalfLifeMode = "DECAY" | "OFF" | "%future added value";
export type CandleLedgerState = "MISSING" | "PRESENT" | "%future added value";
export type CandlePricingMode = "DISABLED" | "FIXED" | "OFF" | "SUPPLY_SCALED" | "%future added value";
export type CandleUnattributedReason = "ALL_UNRELATED" | "NO_CANDIDATES" | "NO_RELATED_KEEPERS" | "WINDOW_RELEASED" | "%future added value";
export type CandleTabLedgerQuery$variables = {
  limit?: number | null | undefined;
};
export type CandleTabLedgerQuery$data = {
  readonly candleLedger: {
    readonly __typename: "CandleLedgerReady";
    readonly balanceError: string | null | undefined;
    readonly balances: ReadonlyArray<{
      readonly balanceMilli: string;
      readonly decayedMilli: string;
      readonly equipped: {
        readonly back: string | null | undefined;
        readonly base: string | null | undefined;
        readonly face: string | null | undefined;
        readonly hand: string | null | undefined;
        readonly head: string | null | undefined;
        readonly neck: string | null | undefined;
      };
      readonly keeper: string;
      readonly lastEventUnix: number | null | undefined;
      readonly ownedItems: ReadonlyArray<string>;
    }>;
    readonly diagnostics: {
      readonly backlogFencedCount: number;
      readonly heldWindowsCount: number;
      readonly items: ReadonlyArray<{
        readonly atUnix: number;
        readonly candidateKeeperCount: number | null | undefined;
        readonly candidateTaskCount: number | null | undefined;
        readonly diagnosticHint: string;
        readonly goalId: string;
        readonly kind: CandleDiagnosticKind;
        readonly linkedTaskCount: number;
        readonly observation: string;
        readonly reason: CandleUnattributedReason | null | undefined;
        readonly title: string | null | undefined;
      }>;
      readonly unattributedCount: number;
      readonly zeroLinkedTasksGoals: number;
    };
    readonly ledgerState: CandleLedgerState;
    readonly policy: {
      readonly configuration: CandleConfigurationState;
      readonly disabledReason: string | null | undefined;
      readonly halfLife: {
        readonly halfLifeHours: number | null | undefined;
        readonly halfLifeSec: number | null | undefined;
        readonly mode: CandleHalfLifeMode;
      };
      readonly pricingMode: CandlePricingMode;
    };
    readonly recentEvents: ReadonlyArray<{
      readonly allocations: ReadonlyArray<{
        readonly amountMilli: string;
      }>;
      readonly amountMilli: string | null | undefined;
      readonly atRfc3339: string;
      readonly atUnix: number;
      readonly kind: CandleEventKind;
      readonly seq: number;
      readonly totalMilli: string | null | undefined;
    }>;
    readonly supply: {
      readonly activeKeepers: number;
      readonly burnedMilli: string;
      readonly circulatingMilli: string;
      readonly issuedMilli: string;
      readonly totalSupplyMilli: string;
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
export type CandleTabLedgerQuery = {
  response: CandleTabLedgerQuery$data;
  variables: CandleTabLedgerQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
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
  "name": "kind",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "atUnix",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "amountMilli",
  "storageKey": null
},
v5 = [
  {
    "alias": null,
    "args": [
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
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "halfLifeSec",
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
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "totalSupplyMilli",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "activeKeepers",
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
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "CandleEquipment",
                "kind": "LinkedField",
                "name": "equipped",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "face",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "neck",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "head",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "hand",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "base",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "back",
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
            "concreteType": "CandleDiagnostics",
            "kind": "LinkedField",
            "name": "diagnostics",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "unattributedCount",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "backlogFencedCount",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "zeroLinkedTasksGoals",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "heldWindowsCount",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "CandleDiagnosticItem",
                "kind": "LinkedField",
                "name": "items",
                "plural": true,
                "selections": [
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
                    "name": "title",
                    "storageKey": null
                  },
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "observation",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "linkedTaskCount",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "candidateTaskCount",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "candidateKeeperCount",
                    "storageKey": null
                  },
                  (v3/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "diagnosticHint",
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
              (v3/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "atRfc3339",
                "storageKey": null
              },
              (v1/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "totalMilli",
                "storageKey": null
              },
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "CandleAllocation",
                "kind": "LinkedField",
                "name": "allocations",
                "plural": true,
                "selections": [
                  (v4/*:: as any*/)
                ],
                "storageKey": null
              }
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
          (v2/*:: as any*/)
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
    "name": "CandleTabLedgerQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "CandleTabLedgerQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "f7c7c5282b3e66d5dece3dbeb209c18d",
    "id": "a4fe31cc19684ee6af7aa565208b811c3689cbb64e17de715106dc679e5a65ea",
    "metadata": {},
    "name": "CandleTabLedgerQuery",
    "operationKind": "query",
    "text": "query CandleTabLedgerQuery(\n  $limit: Int\n) {\n  candleLedger(limit: $limit) {\n    __typename\n    ... on CandleLedgerReady {\n      ledgerState\n      totalEvents\n      balanceError\n      policy {\n        configuration\n        disabledReason\n        pricingMode\n        halfLife {\n          mode\n          halfLifeHours\n          halfLifeSec\n        }\n      }\n      supply {\n        issuedMilli\n        burnedMilli\n        circulatingMilli\n        totalSupplyMilli\n        activeKeepers\n      }\n      balances {\n        keeper\n        balanceMilli\n        decayedMilli\n        lastEventUnix\n        ownedItems\n        equipped {\n          face\n          neck\n          head\n          hand\n          base\n          back\n        }\n      }\n      diagnostics {\n        unattributedCount\n        backlogFencedCount\n        zeroLinkedTasksGoals\n        heldWindowsCount\n        items {\n          goalId\n          title\n          kind\n          reason\n          observation\n          linkedTaskCount\n          candidateTaskCount\n          candidateKeeperCount\n          atUnix\n          diagnosticHint\n        }\n      }\n      recentEvents {\n        seq\n        atUnix\n        atRfc3339\n        kind\n        totalMilli\n        amountMilli\n        allocations {\n          amountMilli\n        }\n      }\n    }\n    ... on CandleLedgerUnavailable {\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "9d1341ab517e49b2a8b49647387b66ff";

export default node;
