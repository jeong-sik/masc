/**
 * @generated SignedSource<<c85fe47b5e9f83efbebf38668b9c4182>>
 * @relayHash f110e49d4720f4e47284690e2abed028
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 745492bda38f948e595aa57f319969e5fe216e0769b1769d81aff624219a6b8d

import { ConcreteRequest } from 'relay-runtime';
export type CandleConfigurationState = "DISABLED" | "ENABLED" | "OFF" | "%future added value";
export type CandleHalfLifeMode = "DECAY" | "OFF" | "%future added value";
export type CandleLedgerState = "MISSING" | "PRESENT" | "%future added value";
export type CandlePricingMode = "DISABLED" | "FIXED" | "OFF" | "SUPPLY_SCALED" | "%future added value";
export type PulseCandleLedgerQuery$variables = {
  limit?: number | null | undefined;
};
export type PulseCandleLedgerQuery$data = {
  readonly candleLedger: {
    readonly __typename: "CandleLedgerReady";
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
    readonly supply: {
      readonly activeKeepers: number;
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
export type PulseCandleLedgerQuery = {
  response: PulseCandleLedgerQuery$data;
  variables: PulseCandleLedgerQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "limit"
  }
],
v1 = [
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
          }
        ],
        "type": "CandleLedgerReady",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reason",
            "storageKey": null
          }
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
    "name": "PulseCandleLedgerQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PulseCandleLedgerQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "f110e49d4720f4e47284690e2abed028",
    "id": "745492bda38f948e595aa57f319969e5fe216e0769b1769d81aff624219a6b8d",
    "metadata": {},
    "name": "PulseCandleLedgerQuery",
    "operationKind": "query",
    "text": "query PulseCandleLedgerQuery(\n  $limit: Int\n) {\n  candleLedger(limit: $limit) {\n    __typename\n    ... on CandleLedgerReady {\n      ledgerState\n      totalEvents\n      policy {\n        configuration\n        disabledReason\n        pricingMode\n        halfLife {\n          mode\n          halfLifeHours\n        }\n      }\n      supply {\n        issuedMilli\n        burnedMilli\n        circulatingMilli\n        activeKeepers\n      }\n    }\n    ... on CandleLedgerUnavailable {\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "733cd4c0fa89b65d158d6f086ddac57b";

export default node;
