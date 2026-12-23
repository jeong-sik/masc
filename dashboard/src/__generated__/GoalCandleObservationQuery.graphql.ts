/**
 * @generated SignedSource<<409c891e6451b92b5f0b32ab03121e01>>
 * @relayHash d90d9de0e2fc59dd95ee5604d2ba2e19
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 924fc62385d329efa76314e41c712adcb63c1f1b09d7e607706efdbc8f110b3f

import { ConcreteRequest } from 'relay-runtime';
export type CandleConfigurationState = "DISABLED" | "ENABLED" | "OFF" | "%future added value";
export type GoalCandleExecutionState = "NOT_OBSERVED" | "%future added value";
export type GoalCandleHoldOrigin = "DERIVED_CANDIDATES" | "STORED" | "%future added value";
export type GoalCandleLedgerState = "MISSING" | "OBSERVED" | "UNAVAILABLE" | "%future added value";
export type GoalCandlePayoutState = "HELD" | "INCONSISTENT" | "NO_RECORDED_OBLIGATION" | "OWED" | "PAID" | "PAYOUT_FAILED" | "UNATTRIBUTED" | "%future added value";
export type GoalCandleUnavailableReason = "INVALID_ROW" | "LOCKED" | "UNREADABLE" | "%future added value";
export type GoalCandleObservationQuery$variables = {
  expectedBasePath: string;
  expectedMascRoot: string;
  goalId: string;
};
export type GoalCandleObservationQuery$data = {
  readonly goalCandle: {
    readonly __typename: "GoalCandleInvalidWorkspace";
    readonly message: string;
  } | {
    readonly __typename: "GoalCandleObserved";
    readonly configuration: CandleConfigurationState;
    readonly executionReason: string;
    readonly executionState: GoalCandleExecutionState;
    readonly goalId: string;
    readonly ledger: {
      readonly payout: {
        readonly origin: GoalCandleHoldOrigin | null | undefined;
        readonly requestId: string | null | undefined;
        readonly state: GoalCandlePayoutState;
        readonly verificationRunId: string | null | undefined;
      } | null | undefined;
      readonly state: GoalCandleLedgerState;
      readonly unavailableReason: GoalCandleUnavailableReason | null | undefined;
    };
    readonly observationJson: string;
  } | {
    readonly __typename: "GoalCandleWorkspaceMismatch";
    readonly message: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type GoalCandleObservationQuery = {
  response: GoalCandleObservationQuery$data;
  variables: GoalCandleObservationQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "expectedBasePath"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "expectedMascRoot"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "goalId"
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "state",
  "storageKey": null
},
v4 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "message",
    "storageKey": null
  }
],
v5 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "expectedBasePath",
        "variableName": "expectedBasePath"
      },
      {
        "kind": "Variable",
        "name": "expectedMascRoot",
        "variableName": "expectedMascRoot"
      },
      {
        "kind": "Variable",
        "name": "goalId",
        "variableName": "goalId"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "goalCandle",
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
            "name": "goalId",
            "storageKey": null
          },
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
            "name": "executionState",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "executionReason",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "observationJson",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "GoalCandleLedger",
            "kind": "LinkedField",
            "name": "ledger",
            "plural": false,
            "selections": [
              (v3/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "unavailableReason",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "GoalCandlePayout",
                "kind": "LinkedField",
                "name": "payout",
                "plural": false,
                "selections": [
                  (v3/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "origin",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "requestId",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "verificationRunId",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "GoalCandleObserved",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v4/*:: as any*/),
        "type": "GoalCandleWorkspaceMismatch",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v4/*:: as any*/),
        "type": "GoalCandleInvalidWorkspace",
        "abstractKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "GoalCandleObservationQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v2/*:: as any*/),
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "GoalCandleObservationQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "d90d9de0e2fc59dd95ee5604d2ba2e19",
    "id": "924fc62385d329efa76314e41c712adcb63c1f1b09d7e607706efdbc8f110b3f",
    "metadata": {},
    "name": "GoalCandleObservationQuery",
    "operationKind": "query",
    "text": "query GoalCandleObservationQuery(\n  $goalId: String!\n  $expectedBasePath: String!\n  $expectedMascRoot: String!\n) {\n  goalCandle(goalId: $goalId, expectedBasePath: $expectedBasePath, expectedMascRoot: $expectedMascRoot) {\n    __typename\n    ... on GoalCandleObserved {\n      goalId\n      configuration\n      executionState\n      executionReason\n      observationJson\n      ledger {\n        state\n        unavailableReason\n        payout {\n          state\n          origin\n          requestId\n          verificationRunId\n        }\n      }\n    }\n    ... on GoalCandleWorkspaceMismatch {\n      message\n    }\n    ... on GoalCandleInvalidWorkspace {\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "1f6002464b26b38e51b31a74c1d8ba2b";

export default node;
