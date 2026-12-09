/**
 * @generated SignedSource<<4e1497e856fff5207d943d91be07078c>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type CompletionAuthorityKind = "HUMAN_OPERATOR" | "SYSTEM_LLM_AGENT" | "%future added value";
export type HarnessEvaluationGate = "EVALUATOR_UNAVAILABLE" | "INVALID_VERDICT" | "STRUCTURED_TOOL" | "%future added value";
export type VerificationInfrastructureStage = "LOOKUP_SURFACE" | "REVIEW_PREPARATION" | "%future added value";
export type VerificationToolDisposition = "COMPLETED" | "DEFERRED" | "FAILED" | "%future added value";
export type DashboardVerificationRunsQuery$variables = Record<PropertyKey, never>;
export type DashboardVerificationRunsQuery$data = {
  readonly verificationRuns: {
    readonly generatedAt: string;
    readonly runs: ReadonlyArray<{
      readonly authorityActor: string;
      readonly authorityKind: CompletionAuthorityKind;
      readonly producer: string;
      readonly startedAt: number;
      readonly state: {
        readonly __typename: "VerificationRunCompleted";
        readonly elapsedSeconds: number;
        readonly evaluatorRuntime: string | null | undefined;
        readonly outcome: {
          readonly __typename: "VerificationOutcomeApproved";
          readonly reason: string;
        } | {
          readonly __typename: "VerificationOutcomeCommitFailed";
          readonly detail: string;
        } | {
          readonly __typename: "VerificationOutcomeExecutionPending";
          readonly detail: string;
        } | {
          readonly __typename: "VerificationOutcomeExecutionRepairRequired";
          readonly detail: string;
        } | {
          readonly __typename: "VerificationOutcomeInfrastructureUnavailable";
          readonly detail: string;
          readonly stage: VerificationInfrastructureStage;
        } | {
          readonly __typename: "VerificationOutcomeNotReviewed";
          readonly detail: string;
          readonly gate: HarnessEvaluationGate;
        } | {
          readonly __typename: "VerificationOutcomeRaised";
          readonly detail: string;
        } | {
          readonly __typename: "VerificationOutcomeRejected";
          readonly reason: string;
        } | {
          readonly __typename: "VerificationOutcomeReviewCancelled";
          readonly detail: string;
        } | {
          readonly __typename: "VerificationOutcomeSuperseded";
          readonly authority: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly tools: ReadonlyArray<{
          readonly disposition: VerificationToolDisposition;
          readonly durationMs: number;
          readonly finishedAt: number;
          readonly inputJson: string;
          readonly outputExcerpt: string;
          readonly outputTruncated: boolean;
          readonly toolName: string;
        }>;
      } | {
        readonly __typename: "VerificationRunRunning";
        readonly running: boolean;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly taskId: string;
      readonly verificationId: string;
    }>;
  };
};
export type DashboardVerificationRunsQuery = {
  response: DashboardVerificationRunsQuery$data;
  variables: DashboardVerificationRunsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "generatedAt",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "verificationId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "taskId",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "producer",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "authorityKind",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "authorityActor",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "startedAt",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v8 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reason",
    "storageKey": null
  }
],
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v10 = [
  (v9/*:: as any*/)
],
v11 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "state",
  "plural": false,
  "selections": [
    (v7/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "running",
          "storageKey": null
        }
      ],
      "type": "VerificationRunRunning",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "evaluatorRuntime",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "elapsedSeconds",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": "VerificationToolObservation",
          "kind": "LinkedField",
          "name": "tools",
          "plural": true,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "toolName",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "inputJson",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "disposition",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "outputExcerpt",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "outputTruncated",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "durationMs",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "finishedAt",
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
          "name": "outcome",
          "plural": false,
          "selections": [
            (v7/*:: as any*/),
            {
              "kind": "InlineFragment",
              "selections": (v8/*:: as any*/),
              "type": "VerificationOutcomeApproved",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": (v8/*:: as any*/),
              "type": "VerificationOutcomeRejected",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "stage",
                  "storageKey": null
                },
                (v9/*:: as any*/)
              ],
              "type": "VerificationOutcomeInfrastructureUnavailable",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "gate",
                  "storageKey": null
                },
                (v9/*:: as any*/)
              ],
              "type": "VerificationOutcomeNotReviewed",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": (v10/*:: as any*/),
              "type": "VerificationOutcomeCommitFailed",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": (v10/*:: as any*/),
              "type": "VerificationOutcomeExecutionPending",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": (v10/*:: as any*/),
              "type": "VerificationOutcomeExecutionRepairRequired",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": (v10/*:: as any*/),
              "type": "VerificationOutcomeRaised",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": (v10/*:: as any*/),
              "type": "VerificationOutcomeReviewCancelled",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "authority",
                  "storageKey": null
                }
              ],
              "type": "VerificationOutcomeSuperseded",
              "abstractKey": null
            }
          ],
          "storageKey": null
        }
      ],
      "type": "VerificationRunCompleted",
      "abstractKey": null
    }
  ],
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "DashboardVerificationRunsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "VerificationRunsSnapshot",
        "kind": "LinkedField",
        "name": "verificationRuns",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "VerificationRun",
            "kind": "LinkedField",
            "name": "runs",
            "plural": true,
            "selections": [
              (v1/*:: as any*/),
              (v2/*:: as any*/),
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v11/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "DashboardVerificationRunsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "VerificationRunsSnapshot",
        "kind": "LinkedField",
        "name": "verificationRuns",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "VerificationRun",
            "kind": "LinkedField",
            "name": "runs",
            "plural": true,
            "selections": [
              (v1/*:: as any*/),
              (v2/*:: as any*/),
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v11/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "id",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "32b7d637013e610e3cd0b0e62c29924d",
    "id": null,
    "metadata": {},
    "name": "DashboardVerificationRunsQuery",
    "operationKind": "query",
    "text": "query DashboardVerificationRunsQuery {\n  verificationRuns {\n    generatedAt\n    runs {\n      verificationId\n      taskId\n      producer\n      authorityKind\n      authorityActor\n      startedAt\n      state {\n        __typename\n        ... on VerificationRunRunning {\n          running\n        }\n        ... on VerificationRunCompleted {\n          evaluatorRuntime\n          elapsedSeconds\n          tools {\n            toolName\n            inputJson\n            disposition\n            outputExcerpt\n            outputTruncated\n            durationMs\n            finishedAt\n          }\n          outcome {\n            __typename\n            ... on VerificationOutcomeApproved {\n              reason\n            }\n            ... on VerificationOutcomeRejected {\n              reason\n            }\n            ... on VerificationOutcomeInfrastructureUnavailable {\n              stage\n              detail\n            }\n            ... on VerificationOutcomeNotReviewed {\n              gate\n              detail\n            }\n            ... on VerificationOutcomeCommitFailed {\n              detail\n            }\n            ... on VerificationOutcomeExecutionPending {\n              detail\n            }\n            ... on VerificationOutcomeExecutionRepairRequired {\n              detail\n            }\n            ... on VerificationOutcomeRaised {\n              detail\n            }\n            ... on VerificationOutcomeReviewCancelled {\n              detail\n            }\n            ... on VerificationOutcomeSuperseded {\n              authority\n            }\n          }\n        }\n      }\n      id\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "c897c7a5f557544975a97050f713a5c5";

export default node;
