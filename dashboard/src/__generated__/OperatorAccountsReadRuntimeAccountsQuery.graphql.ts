/**
 * @generated SignedSource<<95acdcdc7dc06fd3fd53de38897e1681>>
 * @relayHash d22f3012bfce20ab7ec5c4324084b7cf
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID c6c5af5513ad366fb13a7e8daa16259bab4f8938c011a379dc82217aa32da879

import { ConcreteRequest } from 'relay-runtime';
export type RuntimeCredentialState = "CLIENT_MANAGED" | "CONFIGURED" | "MISSING" | "NOT_REQUIRED" | "PERSON_SCOPED" | "UNCONFIGURED" | "%future added value";
export type RuntimeStandingCause = "CONNECTION" | "CREDENTIAL" | "KEY_MISSING" | "PAYMENT" | "PROGRAM_MISSING" | "PROVIDER" | "RATE" | "REQUEST" | "WINDOW" | "%future added value";
export type RuntimeStandingState = "BLOCKED" | "BLOCKED_ACCOUNT" | "DEFERRED" | "UNVERIFIED" | "VERIFIED" | "%future added value";
export type RuntimeStandingUntilBy = "MASC" | "PROVIDER" | "%future added value";
export type UsageCreditMark = "RETRACTED" | "UNLIMITED" | "%future added value";
export type UsageOwnLimit = "BALANCE" | "CURRENT" | "EXTRA_CREDIT" | "FIVE_HOUR_EXTRA" | "FREE_REQUESTS" | "INCLUDED_CREDIT" | "KEY_CREDIT" | "KEY_SPEND" | "MONTH" | "PURCHASED_CREDIT" | "SESSION" | "SEVEN_DAY_EXTRA" | "TOOL_CALLS" | "WHOLE_PLAN" | "%future added value";
export type UsageSource = "ANTIGRAVITY_USAGE_READ" | "CLAUDE_CODE_RATE_LIMIT_EVENT" | "CODEX_ACCOUNT_RATE_LIMITS_READ" | "CODEX_ACCOUNT_RATE_LIMITS_UPDATED" | "DEEPSEEK_BALANCE_READ" | "KIMI_CODING_USAGES_READ" | "MUSE_USAGE_READ" | "OLLAMA_BALANCE_READ" | "OPENCODE_GO_USAGE_READ" | "OPENROUTER_CREDITS_READ" | "OPENROUTER_KEY_READ" | "ZAI_QUOTA_LIMIT_READ" | "%future added value";
export type UsageWindowName = "FIVE_HOUR" | "SEVEN_DAY" | "%future added value";
export type UsageWindowRole = "COUNTS_OTHER_USE" | "DISPLAY_ONLY_CREDIT" | "GATES_MODEL_CALLS" | "UNCLASSIFIED_LIMIT" | "%future added value";
export type OperatorAccountsReadRuntimeAccountsQuery$variables = Record<PropertyKey, never>;
export type OperatorAccountsReadRuntimeAccountsQuery$data = {
  readonly runtimeAccounts: ReadonlyArray<{
    readonly accountFactNotedAt: number | null | undefined;
    readonly credentialSource: {
      readonly __typename: "RuntimeAccountCredentialEnv";
      readonly name: string;
    } | {
      readonly __typename: "RuntimeAccountCredentialFile";
      readonly path: string;
    } | {
      readonly __typename: "RuntimeAccountCredentialOfficialClientHome";
      readonly client: string;
      readonly home: string;
    } | {
      readonly __typename: "RuntimeAccountCredentialProviderRow";
      readonly provider: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly credentialState: RuntimeCredentialState;
    readonly label: string;
    readonly providers: ReadonlyArray<{
      readonly displayName: string;
      readonly providerId: string;
    }>;
    readonly runtimeIds: ReadonlyArray<string>;
    readonly scopeId: string;
    readonly standing: {
      readonly cause: RuntimeStandingCause | null | undefined;
      readonly state: RuntimeStandingState;
      readonly until: {
        readonly at: number;
        readonly by: RuntimeStandingUntilBy;
      } | null | undefined;
    } | null | undefined;
    readonly usage: {
      readonly __typename: "RuntimeAccountUsageNotReported";
      readonly since: number;
    } | {
      readonly __typename: "RuntimeAccountUsageReported";
      readonly windows: ReadonlyArray<{
        readonly limitId: string | null | undefined;
        readonly modelGroup: {
          readonly count: number;
          readonly index: number;
        } | null | undefined;
        readonly observedAt: number;
        readonly resetsAt: number | null | undefined;
        readonly role: UsageWindowRole;
        readonly source: UsageSource;
        readonly utilization: {
          readonly __typename: "UsageUtilizationCreditBalance";
          readonly currency: string;
          readonly remaining: number;
          readonly total: number | null | undefined;
        } | {
          readonly __typename: "UsageUtilizationCreditMark";
          readonly mark: UsageCreditMark;
        } | {
          readonly __typename: "UsageUtilizationCreditOverage";
          readonly inUse: boolean;
        } | {
          readonly __typename: "UsageUtilizationFraction";
          readonly fraction: number;
        } | {
          readonly __typename: "UsageUtilizationPercent";
          readonly percent: number;
        } | {
          readonly __typename: "UsageUtilizationUsd";
          readonly limit: number | null | undefined;
          readonly used: number;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly window: {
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
      }>;
    } | {
      readonly __typename: "RuntimeAccountUsageReportedNoWindows";
      readonly observedAt: number;
      readonly source: UsageSource;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
  }>;
};
export type OperatorAccountsReadRuntimeAccountsQuery = {
  response: OperatorAccountsReadRuntimeAccountsQuery$data;
  variables: OperatorAccountsReadRuntimeAccountsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "label",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "name",
    "storageKey": null
  }
],
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "source",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "observedAt",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "limit",
  "storageKey": null
},
v6 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "RuntimeAccount",
    "kind": "LinkedField",
    "name": "runtimeAccounts",
    "plural": true,
    "selections": [
      (v0/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "scopeId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "credentialSource",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": (v2/*:: as any*/),
            "type": "RuntimeAccountCredentialEnv",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "path",
                "storageKey": null
              }
            ],
            "type": "RuntimeAccountCredentialFile",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "client",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "home",
                "storageKey": null
              }
            ],
            "type": "RuntimeAccountCredentialOfficialClientHome",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "provider",
                "storageKey": null
              }
            ],
            "type": "RuntimeAccountCredentialProviderRow",
            "abstractKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "runtimeIds",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "credentialState",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "RuntimeAccountProvider",
        "kind": "LinkedField",
        "name": "providers",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "providerId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "displayName",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "usage",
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
                "name": "since",
                "storageKey": null
              }
            ],
            "type": "RuntimeAccountUsageNotReported",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v3/*:: as any*/),
              (v4/*:: as any*/)
            ],
            "type": "RuntimeAccountUsageReportedNoWindows",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "UsageWindow",
                "kind": "LinkedField",
                "name": "windows",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "limitId",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "UsageModelGroup",
                    "kind": "LinkedField",
                    "name": "modelGroup",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "index",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "count",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "window",
                    "plural": false,
                    "selections": [
                      (v1/*:: as any*/),
                      {
                        "kind": "InlineFragment",
                        "selections": (v2/*:: as any*/),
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
                          (v0/*:: as any*/),
                          (v5/*:: as any*/)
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
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "utilization",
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
                            "name": "fraction",
                            "storageKey": null
                          }
                        ],
                        "type": "UsageUtilizationFraction",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "percent",
                            "storageKey": null
                          }
                        ],
                        "type": "UsageUtilizationPercent",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "used",
                            "storageKey": null
                          },
                          (v5/*:: as any*/)
                        ],
                        "type": "UsageUtilizationUsd",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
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
                          }
                        ],
                        "type": "UsageUtilizationCreditBalance",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "mark",
                            "storageKey": null
                          }
                        ],
                        "type": "UsageUtilizationCreditMark",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "inUse",
                            "storageKey": null
                          }
                        ],
                        "type": "UsageUtilizationCreditOverage",
                        "abstractKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "resetsAt",
                    "storageKey": null
                  },
                  (v4/*:: as any*/),
                  (v3/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "role",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "RuntimeAccountUsageReported",
            "abstractKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "RuntimeStanding",
        "kind": "LinkedField",
        "name": "standing",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "state",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "cause",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "RuntimeStandingUntil",
            "kind": "LinkedField",
            "name": "until",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "at",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "by",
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
        "kind": "ScalarField",
        "name": "accountFactNotedAt",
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
    "name": "OperatorAccountsReadRuntimeAccountsQuery",
    "selections": (v6/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "OperatorAccountsReadRuntimeAccountsQuery",
    "selections": (v6/*:: as any*/)
  },
  "params": {
    "cacheID": "d22f3012bfce20ab7ec5c4324084b7cf",
    "id": "c6c5af5513ad366fb13a7e8daa16259bab4f8938c011a379dc82217aa32da879",
    "metadata": {},
    "name": "OperatorAccountsReadRuntimeAccountsQuery",
    "operationKind": "query",
    "text": "query OperatorAccountsReadRuntimeAccountsQuery {\n  runtimeAccounts {\n    label\n    scopeId\n    credentialSource {\n      __typename\n      ... on RuntimeAccountCredentialEnv {\n        name\n      }\n      ... on RuntimeAccountCredentialFile {\n        path\n      }\n      ... on RuntimeAccountCredentialOfficialClientHome {\n        client\n        home\n      }\n      ... on RuntimeAccountCredentialProviderRow {\n        provider\n      }\n    }\n    runtimeIds\n    credentialState\n    providers {\n      providerId\n      displayName\n    }\n    usage {\n      __typename\n      ... on RuntimeAccountUsageNotReported {\n        since\n      }\n      ... on RuntimeAccountUsageReportedNoWindows {\n        source\n        observedAt\n      }\n      ... on RuntimeAccountUsageReported {\n        windows {\n          limitId\n          modelGroup {\n            index\n            count\n          }\n          window {\n            __typename\n            ... on UsageWindowKindNamed {\n              name\n            }\n            ... on UsageWindowKindMinutes {\n              minutes\n            }\n            ... on UsageWindowKindLabel {\n              label\n              limit\n            }\n          }\n          utilization {\n            __typename\n            ... on UsageUtilizationFraction {\n              fraction\n            }\n            ... on UsageUtilizationPercent {\n              percent\n            }\n            ... on UsageUtilizationUsd {\n              used\n              limit\n            }\n            ... on UsageUtilizationCreditBalance {\n              currency\n              total\n              remaining\n            }\n            ... on UsageUtilizationCreditMark {\n              mark\n            }\n            ... on UsageUtilizationCreditOverage {\n              inUse\n            }\n          }\n          resetsAt\n          observedAt\n          source\n          role\n        }\n      }\n    }\n    standing {\n      state\n      cause\n      until {\n        at\n        by\n      }\n    }\n    accountFactNotedAt\n  }\n}\n"
  }
};
})();

(node as any).hash = "686217701b2e023757119839340b4650";

export default node;
