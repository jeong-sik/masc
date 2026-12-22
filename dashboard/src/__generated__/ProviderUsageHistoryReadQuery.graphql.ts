/**
 * @generated SignedSource<<f139244fb726a67056d76c7c8432ae4f>>
 * @relayHash bb3f890f76233384fe788f621e4a0d5f
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID c17fce320828973d4ba60278579f45fdf112d5beae49e3b37ac45335c94ec1d6

import { ConcreteRequest } from 'relay-runtime';
export type ProviderUsageUtilizationUnit = "CREDIT_BALANCE" | "CREDIT_OVERAGE" | "CREDIT_UNLIMITED" | "FRACTION" | "PERCENT" | "USD" | "%future added value";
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
      readonly kind: string;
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
  "name": "scopeId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "observedAt",
  "storageKey": null
},
v3 = [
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
              (v1/*:: as any*/),
              (v2/*:: as any*/)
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
              (v1/*:: as any*/),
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
                "kind": "ScalarField",
                "name": "kind",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "limitId",
                "storageKey": null
              },
              (v2/*:: as any*/),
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
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "limit",
                "storageKey": null
              },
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
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "ProviderUsageHistoryReadQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "bb3f890f76233384fe788f621e4a0d5f",
    "id": "c17fce320828973d4ba60278579f45fdf112d5beae49e3b37ac45335c94ec1d6",
    "metadata": {},
    "name": "ProviderUsageHistoryReadQuery",
    "operationKind": "query",
    "text": "query ProviderUsageHistoryReadQuery(\n  $days: Int\n) {\n  providerUsageHistory(days: $days) {\n    __typename\n    ... on ProviderUsageHistoryUnavailable {\n      reason\n    }\n    ... on ProviderUsageHistoryReady {\n      days\n      generatedAt\n      sampling\n      unreadableReports\n      reportedNoWindows {\n        scopeId\n        observedAt\n      }\n      points {\n        scopeId\n        source\n        kind\n        limitId\n        observedAt\n        resetsAt\n        unit\n        value\n        limit\n        currency\n        total\n        remaining\n        inUse\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "319d616ddc0be6a59d6afbc9ea29af63";

export default node;
