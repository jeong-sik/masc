/**
 * @generated SignedSource<<acf5ebf7894aa5647cf829a8c50c0f45>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type GoalEvaluatedVerdictDecision = "APPROVED" | "REJECTED" | "%future added value";
export type GoalMeasureDirection = "AT_LEAST" | "AT_MOST" | "%future added value";
export type GoalMirrorStatusKind = "MIRROR_ABSENT" | "MIRROR_DECODES" | "MIRROR_NONREGULAR" | "MIRROR_REJECTED" | "MIRROR_UNREADABLE" | "%future added value";
export type GoalResetStepKind = "INSPECT_PATH" | "REPAIR_FIELD" | "RESET_GOAL_STORE" | "RESTORE_PERMISSION" | "%future added value";
export type GoalUnavailableReasonKind = "MISSING_AFTER_INIT" | "NONREGULAR" | "NOT_JSON" | "SCHEMA_REJECTED" | "UNREADABLE" | "%future added value";
export type GoalVerificationReviewKind = "PROOF" | "%future added value";
export type VerificationToolDisposition = "COMPLETED" | "DEFERRED" | "FAILED" | "%future added value";
export type DashboardGoalVerificationRunsQuery$variables = Record<PropertyKey, never>;
export type DashboardGoalVerificationRunsQuery$data = {
  readonly goalVerificationRuns: {
    readonly generatedAt: string;
    readonly rows: ReadonlyArray<{
      readonly __typename: "GoalVerificationReviewRun";
      readonly authorityActor: string;
      readonly criterion: {
        readonly measure: {
          readonly __typename: "GoalCountMeasure";
          readonly noun: string;
          readonly total: number;
        } | {
          readonly __typename: "GoalDoneWhenMeasure";
          readonly condition: string;
        } | {
          readonly __typename: "GoalQuantityMeasure";
          readonly direction: GoalMeasureDirection;
          readonly target: number;
          readonly unit: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly procedure: string;
        readonly revision: string;
        readonly title: string;
      };
      readonly goalId: string;
      readonly requestId: string;
      readonly reviewKind: GoalVerificationReviewKind;
      readonly runId: string;
      readonly startedAt: number;
      readonly state: {
        readonly __typename: "GoalVerificationRunCompleted";
        readonly elapsedSeconds: number;
        readonly evaluatedVerdict: {
          readonly decision: GoalEvaluatedVerdictDecision;
          readonly reason: string;
        } | null | undefined;
        readonly evaluatorRuntime: string | null | undefined;
        readonly outcome: {
          readonly __typename: "GoalVerificationOutcomeCommitted";
          readonly committed: boolean;
        } | {
          readonly __typename: "GoalVerificationOutcomeDeferred";
          readonly detail: string;
        } | {
          readonly __typename: "GoalVerificationOutcomeRaised";
          readonly detail: string;
        } | {
          readonly __typename: "GoalVerificationOutcomeReviewCancelled";
          readonly detail: string;
        } | {
          readonly __typename: "GoalVerificationOutcomeReviewed";
          readonly reviewed: boolean;
        } | {
          readonly __typename: "GoalVerificationOutcomeSuperseded";
          readonly detail: string;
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
        readonly __typename: "GoalVerificationRunRunning";
        readonly running: boolean;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
    } | {
      readonly __typename: "GoalVerificationScanSkipped";
      readonly runId: string;
      readonly startedAt: number;
      readonly unavailable: {
        readonly field: string | null | undefined;
        readonly file: string;
        readonly mirror: {
          readonly goalCount: number | null | undefined;
          readonly status: GoalMirrorStatusKind;
        };
        readonly reason: GoalUnavailableReasonKind;
        readonly resetStep: GoalResetStepKind;
      };
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    }>;
  };
};
export type DashboardGoalVerificationRunsQuery = {
  response: DashboardGoalVerificationRunsQuery$data;
  variables: DashboardGoalVerificationRunsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "startedAt",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v4 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v5 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "GoalVerificationRunsSnapshot",
    "kind": "LinkedField",
    "name": "goalVerificationRuns",
    "plural": false,
    "selections": [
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
        "concreteType": null,
        "kind": "LinkedField",
        "name": "rows",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v1/*:: as any*/),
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
                "name": "requestId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "GoalCriterion",
                "kind": "LinkedField",
                "name": "criterion",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "revision",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "title",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "procedure",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "measure",
                    "plural": false,
                    "selections": [
                      (v0/*:: as any*/),
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "noun",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "total",
                            "storageKey": null
                          }
                        ],
                        "type": "GoalCountMeasure",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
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
                            "name": "direction",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "target",
                            "storageKey": null
                          }
                        ],
                        "type": "GoalQuantityMeasure",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "condition",
                            "storageKey": null
                          }
                        ],
                        "type": "GoalDoneWhenMeasure",
                        "abstractKey": null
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
                "name": "reviewKind",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "authorityActor",
                "storageKey": null
              },
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "state",
                "plural": false,
                "selections": [
                  (v0/*:: as any*/),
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
                    "type": "GoalVerificationRunRunning",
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
                        "concreteType": "GoalEvaluatedVerdict",
                        "kind": "LinkedField",
                        "name": "evaluatedVerdict",
                        "plural": false,
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "decision",
                            "storageKey": null
                          },
                          (v3/*:: as any*/)
                        ],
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
                          (v0/*:: as any*/),
                          {
                            "kind": "InlineFragment",
                            "selections": [
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "reviewed",
                                "storageKey": null
                              }
                            ],
                            "type": "GoalVerificationOutcomeReviewed",
                            "abstractKey": null
                          },
                          {
                            "kind": "InlineFragment",
                            "selections": [
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "committed",
                                "storageKey": null
                              }
                            ],
                            "type": "GoalVerificationOutcomeCommitted",
                            "abstractKey": null
                          },
                          {
                            "kind": "InlineFragment",
                            "selections": (v4/*:: as any*/),
                            "type": "GoalVerificationOutcomeSuperseded",
                            "abstractKey": null
                          },
                          {
                            "kind": "InlineFragment",
                            "selections": (v4/*:: as any*/),
                            "type": "GoalVerificationOutcomeDeferred",
                            "abstractKey": null
                          },
                          {
                            "kind": "InlineFragment",
                            "selections": (v4/*:: as any*/),
                            "type": "GoalVerificationOutcomeRaised",
                            "abstractKey": null
                          },
                          {
                            "kind": "InlineFragment",
                            "selections": (v4/*:: as any*/),
                            "type": "GoalVerificationOutcomeReviewCancelled",
                            "abstractKey": null
                          }
                        ],
                        "storageKey": null
                      }
                    ],
                    "type": "GoalVerificationRunCompleted",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "GoalVerificationReviewRun",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v1/*:: as any*/),
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "GoalStoreUnavailable",
                "kind": "LinkedField",
                "name": "unavailable",
                "plural": false,
                "selections": [
                  (v3/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "field",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "file",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "GoalMirrorSummary",
                    "kind": "LinkedField",
                    "name": "mirror",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "status",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "goalCount",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "resetStep",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "GoalVerificationScanSkipped",
            "abstractKey": null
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
    "name": "DashboardGoalVerificationRunsQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "DashboardGoalVerificationRunsQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "e5fa0cae049b4f5d291c1e46f079a62f",
    "id": null,
    "metadata": {},
    "name": "DashboardGoalVerificationRunsQuery",
    "operationKind": "query",
    "text": "query DashboardGoalVerificationRunsQuery {\n  goalVerificationRuns {\n    generatedAt\n    rows {\n      __typename\n      ... on GoalVerificationReviewRun {\n        runId\n        goalId\n        requestId\n        criterion {\n          revision\n          title\n          procedure\n          measure {\n            __typename\n            ... on GoalCountMeasure {\n              noun\n              total\n            }\n            ... on GoalQuantityMeasure {\n              unit\n              direction\n              target\n            }\n            ... on GoalDoneWhenMeasure {\n              condition\n            }\n          }\n        }\n        reviewKind\n        authorityActor\n        startedAt\n        state {\n          __typename\n          ... on GoalVerificationRunRunning {\n            running\n          }\n          ... on GoalVerificationRunCompleted {\n            evaluatorRuntime\n            elapsedSeconds\n            evaluatedVerdict {\n              decision\n              reason\n            }\n            tools {\n              toolName\n              inputJson\n              disposition\n              outputExcerpt\n              outputTruncated\n              durationMs\n              finishedAt\n            }\n            outcome {\n              __typename\n              ... on GoalVerificationOutcomeReviewed {\n                reviewed\n              }\n              ... on GoalVerificationOutcomeCommitted {\n                committed\n              }\n              ... on GoalVerificationOutcomeSuperseded {\n                detail\n              }\n              ... on GoalVerificationOutcomeDeferred {\n                detail\n              }\n              ... on GoalVerificationOutcomeRaised {\n                detail\n              }\n              ... on GoalVerificationOutcomeReviewCancelled {\n                detail\n              }\n            }\n          }\n        }\n      }\n      ... on GoalVerificationScanSkipped {\n        runId\n        startedAt\n        unavailable {\n          reason\n          field\n          file\n          mirror {\n            status\n            goalCount\n          }\n          resetStep\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "5a1db2372b0452e8403ba45b9079f05e";

export default node;
