/**
 * @generated SignedSource<<0ce7ff933adbc2498dcaf68358ce4ee8>>
 * @relayHash acba8f1b57a29512e374e9f5fa0f6114
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 136afec9442ce0434576dbb97b965423d4988a09a0677ebe14ad74f1ebce389b

import { ConcreteRequest } from 'relay-runtime';
export type ProviderUsageUtilizationUnit = "CREDIT_BALANCE" | "CREDIT_OVERAGE" | "CREDIT_UNLIMITED" | "FRACTION" | "PERCENT" | "USD" | "%future added value";
export type UsageOwnLimit = "BALANCE" | "CURRENT" | "EXTRA_CREDIT" | "FIVE_HOUR_EXTRA" | "FREE_REQUESTS" | "INCLUDED_CREDIT" | "KEY_CREDIT" | "KEY_SPEND" | "MONTH" | "PURCHASED_CREDIT" | "SESSION" | "SEVEN_DAY_EXTRA" | "TOOL_CALLS" | "WHOLE_PLAN" | "%future added value";
export type UsageWindowName = "FIVE_HOUR" | "SEVEN_DAY" | "%future added value";
export type ProviderUsageHistoryReadQuery$variables = {
  days?: number | null | undefined;
};
export type ProviderUsageHistoryReadQuery$data = {
  readonly providerUsageHistory: {
    readonly __typename: "ProviderUsageHistoryReady";
    readonly days: number;
    readonly generatedAt: number;
    readonly points: ReadonlyArray<{
      readonly currency: string | null | undefined;
      readonly inUse: boolean | null | undefined;
      readonly kind: {
        readonly __typename: "UsageWindowKindLabel";
        readonly label: string;
        readonly limit: UsageOwnLimit | null | undefined;
      } | {
        readonly __typename: "UsageWindowKindMinutes";
        readonly minutes: number;
      } | {
        readonly __typename: "UsageWindowKindNamed";
        readonly name: UsageWindowName;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly limit: number | null | undefined;
      readonly limitId: string | null | undefined;
      readonly observedAt: number;
      readonly remaining: number | null | undefined;
      readonly resetsAt: number | null | undefined;
      readonly scopeId: string;
      readonly source: string;
      readonly total: number | null | undefined;
      readonly unit: ProviderUsageUtilizationUnit;
      readonly value: number | null | undefined;
    }>;
    readonly reportedNoWindows: ReadonlyArray<{
      readonly observedAt: number;
      readonly scopeId: string;
    }>;
    readonly sampling: string;
    readonly unreadableReports: number;
  } | {
    readonly __typename: "ProviderUsageHistoryUnavailable";
    readonly reason: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type ProviderUsageHistoryReadQuery = {
  response: ProviderUsageHistoryReadQuery$data;
  variables: ProviderUsageHistoryReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "days"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "scopeId",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "observedAt",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "limit",
  "storageKey": null
},
v5 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "days",
        "variableName": "days"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "providerUsageHistory",
    "plural": false,
    "selections": [
      (v1/*:: as any*/),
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
        "type": "ProviderUsageHistoryUnavailable",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "days",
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
            "name": "sampling",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unreadableReports",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "ProviderUsageReportedNoWindows",
            "kind": "LinkedField",
            "name": "reportedNoWindows",
            "plural": true,
            "selections": [
              (v2/*:: as any*/),
              (v3/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "ProviderUsageHistoryPoint",
            "kind": "LinkedField",
            "name": "points",
            "plural": true,
            "selections": [
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "source",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "kind",
                "plural": false,
                "selections": [
                  (v1/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "name",
                        "storageKey": null
                      }
                    ],
                    "type": "UsageWindowKindNamed",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "minutes",
                        "storageKey": null
                      }
                    ],
                    "type": "UsageWindowKindMinutes",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "label",
                        "storageKey": null
                      },
                      (v4/*:: as any*/)
                    ],
                    "type": "UsageWindowKindLabel",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "limitId",
                "storageKey": null
              },
              (v3/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "resetsAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "unit",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "value",
                "storageKey": null
              },
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "currency",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "total",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "remaining",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "inUse",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "ProviderUsageHistoryReady",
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
    "name": "ProviderUsageHistoryReadQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "ProviderUsageHistoryReadQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "acba8f1b57a29512e374e9f5fa0f6114",
    "id": "136afec9442ce0434576dbb97b965423d4988a09a0677ebe14ad74f1ebce389b",
    "metadata": {},
    "name": "ProviderUsageHistoryReadQuery",
    "operationKind": "query",
    "text": "query ProviderUsageHistoryReadQuery(\n  $days: Int\n) {\n  providerUsageHistory(days: $days) {\n    __typename\n    ... on ProviderUsageHistoryUnavailable {\n      reason\n    }\n    ... on ProviderUsageHistoryReady {\n      days\n      generatedAt\n      sampling\n      unreadableReports\n      reportedNoWindows {\n        scopeId\n        observedAt\n      }\n      points {\n        scopeId\n        source\n        kind {\n          __typename\n          ... on UsageWindowKindNamed {\n            name\n          }\n          ... on UsageWindowKindMinutes {\n            minutes\n          }\n          ... on UsageWindowKindLabel {\n            label\n            limit\n          }\n        }\n        limitId\n        observedAt\n        resetsAt\n        unit\n        value\n        limit\n        currency\n        total\n        remaining\n        inUse\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "37484b4b536d7795a78bed6c3601e852";

export default node;
