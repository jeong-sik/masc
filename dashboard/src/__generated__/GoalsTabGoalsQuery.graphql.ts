/**
 * @generated SignedSource<<af3ce220630fb6e970a27fcdfa980c4f>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type GoalMirrorStatusKind = "MIRROR_ABSENT" | "MIRROR_DECODES" | "MIRROR_NONREGULAR" | "MIRROR_REJECTED" | "MIRROR_UNREADABLE" | "%future added value";
export type GoalResetStepKind = "INSPECT_PATH" | "REPAIR_FIELD" | "RESET_GOAL_STORE" | "RESTORE_PERMISSION" | "%future added value";
export type GoalUnavailableReasonKind = "MISSING_AFTER_INIT" | "NONREGULAR" | "NOT_JSON" | "SCHEMA_REJECTED" | "UNREADABLE" | "%future added value";
export type GoalsTabGoalsQuery$variables = Record<PropertyKey, never>;
export type GoalsTabGoalsQuery$data = {
  readonly goals: {
    readonly __typename: "ApprovalQueueUnavailable";
    readonly operatorDetail: string;
    readonly title: string;
  } | {
    readonly __typename: "GoalStoreUnavailable";
    readonly field: string | null | undefined;
    readonly file: string;
    readonly mirror: {
      readonly goalCount: number | null | undefined;
      readonly status: GoalMirrorStatusKind;
    };
    readonly reason: GoalUnavailableReasonKind;
    readonly resetStep: GoalResetStepKind;
  } | {
    readonly __typename: "GoalTaskLinksUnavailable";
    readonly goals: ReadonlyArray<{
      readonly " $fragmentSpreads": FragmentRefs<"GoalEvidenceMeasurement_goal" | "GoalVerificationRunsProof_goal" | "GoalVerificationRunsSection_goal" | "GoalsTabCoreGoal_goal">;
    }>;
  } | {
    readonly __typename: "GoalsSnapshot";
    readonly goals: ReadonlyArray<{
      readonly " $fragmentSpreads": FragmentRefs<"GoalEvidenceMeasurement_goal" | "GoalVerificationRunsProof_goal" | "GoalVerificationRunsSection_goal" | "GoalsTabCoreGoal_goal" | "GoalsTabWorkGoal_goal">;
    }>;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type GoalsTabGoalsQuery = {
  response: GoalsTabGoalsQuery$data;
  variables: GoalsTabGoalsQuery$variables;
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
  "name": "goalId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "criterionRevision",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "total",
  "storageKey": null
},
v5 = {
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
        (v4/*:: as any*/)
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
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "procedure",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "dueDate",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "priority",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalPhase",
  "kind": "LinkedField",
  "name": "phase",
  "plural": false,
  "selections": [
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
      "name": "resumePhase",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "lastReviewNote",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAt",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "updatedAt",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v14 = [
  (v13/*:: as any*/)
],
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v16 = [
  (v15/*:: as any*/)
],
v17 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "criterionReview",
  "plural": false,
  "selections": [
    (v0/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": (v14/*:: as any*/),
      "type": "GoalCriterionReviewViable",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v14/*:: as any*/),
      "type": "GoalCriterionReviewNeedsRevision",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v16/*:: as any*/),
      "type": "GoalCriterionReviewUnavailable",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v16/*:: as any*/),
      "type": "GoalCriterionReviewExecutionUnknown",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v16/*:: as any*/),
      "type": "GoalCriterionReviewPending",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v16/*:: as any*/),
      "type": "GoalCriterionReviewDeferred",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "unchecked",
          "storageKey": null
        }
      ],
      "type": "GoalCriterionReviewUnchecked",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "dispatching",
          "storageKey": null
        }
      ],
      "type": "GoalCriterionReviewDispatching",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "judgmentPending",
          "storageKey": null
        }
      ],
      "type": "GoalCriterionReviewJudgmentPending",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "superseded",
          "storageKey": null
        }
      ],
      "type": "GoalCriterionReviewSuperseded",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v18 = {
  "kind": "InlineFragment",
  "selections": (v16/*:: as any*/),
  "type": "GoalVerificationLedgerError",
  "abstractKey": null
},
v19 = {
  "kind": "InlineFragment",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "idle",
      "storageKey": null
    }
  ],
  "type": "GoalCompletionIdle",
  "abstractKey": null
},
v20 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "requestId",
  "storageKey": null
},
v21 = {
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
    (v3/*:: as any*/),
    (v6/*:: as any*/),
    (v5/*:: as any*/)
  ],
  "storageKey": null
},
v22 = {
  "kind": "InlineFragment",
  "selections": [
    (v20/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "requestedAt",
      "storageKey": null
    },
    (v21/*:: as any*/)
  ],
  "type": "GoalProofPending",
  "abstractKey": null
},
v23 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "verificationRunId",
  "storageKey": null
},
v24 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "actor",
  "storageKey": null
},
v25 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reference",
  "storageKey": null
},
v26 = [
  (v25/*:: as any*/)
],
v27 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "evidence",
  "plural": false,
  "selections": [
    (v0/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": (v26/*:: as any*/),
      "type": "EvidenceArtifact",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v26/*:: as any*/),
      "type": "EvidenceBoardPost",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v26/*:: as any*/),
      "type": "EvidenceFusionRun",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v26/*:: as any*/),
      "type": "EvidenceNote",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v26/*:: as any*/),
      "type": "EvidenceTask",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v26/*:: as any*/),
      "type": "EvidenceUnresolvable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v28 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "recordedAt",
  "storageKey": null
},
v29 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalProofVerdict",
  "kind": "LinkedField",
  "name": "verdict",
  "plural": false,
  "selections": [
    (v20/*:: as any*/),
    (v23/*:: as any*/),
    (v24/*:: as any*/),
    (v27/*:: as any*/),
    (v28/*:: as any*/),
    (v21/*:: as any*/)
  ],
  "storageKey": null
},
v30 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "creationToProofSeconds",
  "storageKey": null
},
v31 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "timing",
  "plural": false,
  "selections": [
    (v0/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        (v30/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "provenAt",
          "storageKey": null
        }
      ],
      "type": "GoalConfirmationAwaitingTiming",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v30/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "proofToConfirmationSeconds",
          "storageKey": null
        }
      ],
      "type": "GoalConfirmationCompletedTiming",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v32 = {
  "kind": "InlineFragment",
  "selections": [
    (v13/*:: as any*/),
    (v29/*:: as any*/)
  ],
  "type": "GoalProofRefuted",
  "abstractKey": null
},
v33 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "operatorId",
  "storageKey": null
},
v34 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "confirmedAt",
  "storageKey": null
},
v35 = {
  "kind": "InlineDataFragmentSpread",
  "name": "GoalsTabCoreGoal_goal",
  "selections": [
    (v1/*:: as any*/),
    (v2/*:: as any*/),
    (v3/*:: as any*/),
    (v5/*:: as any*/),
    (v6/*:: as any*/),
    (v7/*:: as any*/),
    (v8/*:: as any*/),
    (v9/*:: as any*/),
    (v10/*:: as any*/),
    (v11/*:: as any*/),
    (v12/*:: as any*/),
    (v17/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "verification",
      "plural": false,
      "selections": [
        (v0/*:: as any*/),
        (v18/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "concreteType": null,
              "kind": "LinkedField",
              "name": "completion",
              "plural": false,
              "selections": [
                (v0/*:: as any*/),
                (v19/*:: as any*/),
                (v22/*:: as any*/),
                {
                  "kind": "InlineFragment",
                  "selections": [
                    (v29/*:: as any*/),
                    (v31/*:: as any*/)
                  ],
                  "type": "GoalProofProven",
                  "abstractKey": null
                },
                (v32/*:: as any*/),
                {
                  "kind": "InlineFragment",
                  "selections": [
                    (v33/*:: as any*/),
                    (v34/*:: as any*/),
                    (v29/*:: as any*/),
                    (v31/*:: as any*/)
                  ],
                  "type": "GoalHumanConfirmed",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": [
                    {
                      "alias": null,
                      "args": null,
                      "concreteType": null,
                      "kind": "LinkedField",
                      "name": "historicalCompletion",
                      "plural": false,
                      "selections": [
                        (v0/*:: as any*/),
                        (v22/*:: as any*/),
                        {
                          "kind": "InlineFragment",
                          "selections": [
                            (v29/*:: as any*/)
                          ],
                          "type": "GoalHistoricalProofProven",
                          "abstractKey": null
                        },
                        (v32/*:: as any*/),
                        {
                          "kind": "InlineFragment",
                          "selections": [
                            (v33/*:: as any*/),
                            (v34/*:: as any*/),
                            (v29/*:: as any*/)
                          ],
                          "type": "GoalHistoricalHumanConfirmed",
                          "abstractKey": null
                        }
                      ],
                      "storageKey": null
                    }
                  ],
                  "type": "GoalStaleCriterion",
                  "abstractKey": null
                }
              ],
              "storageKey": null
            }
          ],
          "type": "GoalVerificationRecord",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "args": null,
  "argumentDefinitions": ([]/*:: as any*/)
},
v36 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalLinkedTaskSummary",
  "kind": "LinkedField",
  "name": "linkedTaskSummary",
  "plural": false,
  "selections": [
    (v4/*:: as any*/)
  ],
  "storageKey": null
},
v37 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v38 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "taskId",
  "storageKey": null
},
v39 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "assignee",
    "storageKey": null
  }
],
v40 = {
  "alias": null,
  "args": null,
  "concreteType": "Task",
  "kind": "LinkedField",
  "name": "tasks",
  "plural": true,
  "selections": [
    (v37/*:: as any*/),
    (v38/*:: as any*/),
    (v3/*:: as any*/),
    (v8/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "lifecycle",
      "plural": false,
      "selections": [
        (v0/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": (v39/*:: as any*/),
          "type": "TaskAwaitingVerification",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v39/*:: as any*/),
          "type": "TaskClaimed",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v39/*:: as any*/),
          "type": "TaskDone",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v39/*:: as any*/),
          "type": "TaskInProgress",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "storageKey": null
},
v41 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "pendingApprovalCount",
  "storageKey": null
},
v42 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "activity",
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
          "name": "source",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "lastActivityAt",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "stagnationSeconds",
          "storageKey": null
        }
      ],
      "type": "GoalActivityObserved",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "unavailable",
          "storageKey": null
        },
        (v15/*:: as any*/)
      ],
      "type": "GoalActivityUnavailable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v43 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "GoalEvidenceMeasurement_goal"
},
v44 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "GoalVerificationRunsSection_goal"
},
v45 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "GoalVerificationRunsProof_goal"
},
v46 = {
  "kind": "InlineFragment",
  "selections": [
    (v13/*:: as any*/),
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
  "type": "GoalStoreUnavailable",
  "abstractKey": null
},
v47 = {
  "kind": "InlineFragment",
  "selections": [
    (v3/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "operatorDetail",
      "storageKey": null
    }
  ],
  "type": "ApprovalQueueUnavailable",
  "abstractKey": null
},
v48 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runId",
  "storageKey": null
},
v49 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalProofVerdict",
  "kind": "LinkedField",
  "name": "verdict",
  "plural": false,
  "selections": [
    (v20/*:: as any*/),
    (v23/*:: as any*/),
    (v24/*:: as any*/),
    (v27/*:: as any*/),
    (v28/*:: as any*/),
    (v21/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "verificationRun",
      "plural": false,
      "selections": [
        (v0/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": [
            (v48/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "authorityActor",
              "storageKey": null
            },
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
                        (v13/*:: as any*/)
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
                          "selections": (v16/*:: as any*/),
                          "type": "GoalVerificationOutcomeDeferred",
                          "abstractKey": null
                        },
                        {
                          "kind": "InlineFragment",
                          "selections": (v16/*:: as any*/),
                          "type": "GoalVerificationOutcomeRaised",
                          "abstractKey": null
                        },
                        {
                          "kind": "InlineFragment",
                          "selections": (v16/*:: as any*/),
                          "type": "GoalVerificationOutcomeSuperseded",
                          "abstractKey": null
                        },
                        {
                          "kind": "InlineFragment",
                          "selections": (v16/*:: as any*/),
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
          "selections": (v14/*:: as any*/),
          "type": "GoalVerificationReviewRunUnavailable",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            (v37/*:: as any*/)
          ],
          "type": "Node",
          "abstractKey": "__isNode"
        }
      ],
      "storageKey": null
    }
  ],
  "storageKey": null
},
v50 = {
  "kind": "InlineFragment",
  "selections": [
    (v13/*:: as any*/),
    (v49/*:: as any*/)
  ],
  "type": "GoalProofRefuted",
  "abstractKey": null
},
v51 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "verification",
  "plural": false,
  "selections": [
    (v0/*:: as any*/),
    (v18/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "concreteType": null,
          "kind": "LinkedField",
          "name": "completion",
          "plural": false,
          "selections": [
            (v0/*:: as any*/),
            (v19/*:: as any*/),
            (v22/*:: as any*/),
            {
              "kind": "InlineFragment",
              "selections": [
                (v49/*:: as any*/),
                (v31/*:: as any*/)
              ],
              "type": "GoalProofProven",
              "abstractKey": null
            },
            (v50/*:: as any*/),
            {
              "kind": "InlineFragment",
              "selections": [
                (v33/*:: as any*/),
                (v34/*:: as any*/),
                (v49/*:: as any*/),
                (v31/*:: as any*/)
              ],
              "type": "GoalHumanConfirmed",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "concreteType": null,
                  "kind": "LinkedField",
                  "name": "historicalCompletion",
                  "plural": false,
                  "selections": [
                    (v0/*:: as any*/),
                    (v22/*:: as any*/),
                    {
                      "kind": "InlineFragment",
                      "selections": [
                        (v49/*:: as any*/)
                      ],
                      "type": "GoalHistoricalProofProven",
                      "abstractKey": null
                    },
                    (v50/*:: as any*/),
                    {
                      "kind": "InlineFragment",
                      "selections": [
                        (v33/*:: as any*/),
                        (v34/*:: as any*/),
                        (v49/*:: as any*/)
                      ],
                      "type": "GoalHistoricalHumanConfirmed",
                      "abstractKey": null
                    }
                  ],
                  "storageKey": null
                }
              ],
              "type": "GoalStaleCriterion",
              "abstractKey": null
            }
          ],
          "storageKey": null
        }
      ],
      "type": "GoalVerificationRecord",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v52 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "measurement",
  "plural": false,
  "selections": [
    (v0/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        (v2/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "observedValue",
          "storageKey": null
        },
        (v24/*:: as any*/),
        (v28/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "concreteType": null,
          "kind": "LinkedField",
          "name": "evidence",
          "plural": false,
          "selections": [
            (v0/*:: as any*/),
            {
              "kind": "TypeDiscriminator",
              "abstractKey": "__isEvidenceReference"
            },
            {
              "kind": "InlineFragment",
              "selections": [
                (v25/*:: as any*/),
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "path",
                  "storageKey": null
                }
              ],
              "type": "EvidenceArtifact",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": [
                (v25/*:: as any*/),
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "text",
                  "storageKey": null
                }
              ],
              "type": "EvidenceNote",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": [
                (v25/*:: as any*/),
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "postId",
                  "storageKey": null
                }
              ],
              "type": "EvidenceBoardPost",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": [
                (v25/*:: as any*/),
                (v48/*:: as any*/)
              ],
              "type": "EvidenceFusionRun",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": [
                (v25/*:: as any*/),
                (v38/*:: as any*/)
              ],
              "type": "EvidenceTask",
              "abstractKey": null
            }
          ],
          "storageKey": null
        }
      ],
      "type": "GoalMeasurementReported",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v2/*:: as any*/)
      ],
      "type": "GoalMeasurementNotRecorded",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v16/*:: as any*/),
      "type": "GoalMeasurementUnavailable",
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
    "name": "GoalsTabGoalsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "goals",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "Goal",
                "kind": "LinkedField",
                "name": "goals",
                "plural": true,
                "selections": [
                  (v35/*:: as any*/),
                  {
                    "kind": "InlineDataFragmentSpread",
                    "name": "GoalsTabWorkGoal_goal",
                    "selections": [
                      (v36/*:: as any*/),
                      (v40/*:: as any*/),
                      (v41/*:: as any*/),
                      (v42/*:: as any*/)
                    ],
                    "args": null,
                    "argumentDefinitions": []
                  },
                  (v43/*:: as any*/),
                  (v44/*:: as any*/),
                  (v45/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "GoalsSnapshot",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "Goal",
                "kind": "LinkedField",
                "name": "goals",
                "plural": true,
                "selections": [
                  (v35/*:: as any*/),
                  (v43/*:: as any*/),
                  (v44/*:: as any*/),
                  (v45/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "GoalTaskLinksUnavailable",
            "abstractKey": null
          },
          (v46/*:: as any*/),
          (v47/*:: as any*/)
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
    "name": "GoalsTabGoalsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "goals",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "Goal",
                "kind": "LinkedField",
                "name": "goals",
                "plural": true,
                "selections": [
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/),
                  (v12/*:: as any*/),
                  (v17/*:: as any*/),
                  (v51/*:: as any*/),
                  (v36/*:: as any*/),
                  (v40/*:: as any*/),
                  (v41/*:: as any*/),
                  (v42/*:: as any*/),
                  (v52/*:: as any*/),
                  (v37/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "GoalsSnapshot",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "Goal",
                "kind": "LinkedField",
                "name": "goals",
                "plural": true,
                "selections": [
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/),
                  (v12/*:: as any*/),
                  (v17/*:: as any*/),
                  (v51/*:: as any*/),
                  (v52/*:: as any*/),
                  (v37/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "GoalTaskLinksUnavailable",
            "abstractKey": null
          },
          (v46/*:: as any*/),
          (v47/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "a59d639e37bef849e8d33c67b8890468",
    "id": null,
    "metadata": {},
    "name": "GoalsTabGoalsQuery",
    "operationKind": "query",
    "text": "query GoalsTabGoalsQuery {\n  goals {\n    __typename\n    ... on GoalsSnapshot {\n      goals {\n        ...GoalsTabCoreGoal_goal\n        ...GoalsTabWorkGoal_goal\n        ...GoalEvidenceMeasurement_goal\n        ...GoalVerificationRunsSection_goal\n        ...GoalVerificationRunsProof_goal\n        id\n      }\n    }\n    ... on GoalTaskLinksUnavailable {\n      goals {\n        ...GoalsTabCoreGoal_goal\n        ...GoalEvidenceMeasurement_goal\n        ...GoalVerificationRunsSection_goal\n        ...GoalVerificationRunsProof_goal\n        id\n      }\n    }\n    ... on GoalStoreUnavailable {\n      reason\n      field\n      file\n      mirror {\n        status\n        goalCount\n      }\n      resetStep\n    }\n    ... on ApprovalQueueUnavailable {\n      title\n      operatorDetail\n    }\n  }\n}\n\nfragment GoalEvidenceMeasurement_goal on Goal {\n  measurement {\n    __typename\n    ... on GoalMeasurementReported {\n      criterionRevision\n      observedValue\n      actor\n      recordedAt\n      evidence {\n        __typename\n        ...GoalEvidenceReference_evidence\n      }\n    }\n    ... on GoalMeasurementNotRecorded {\n      criterionRevision\n    }\n    ... on GoalMeasurementUnavailable {\n      detail\n    }\n  }\n}\n\nfragment GoalEvidenceReference_evidence on EvidenceReference {\n  __isEvidenceReference: __typename\n  __typename\n  ... on EvidenceArtifact {\n    reference\n    path\n  }\n  ... on EvidenceNote {\n    reference\n    text\n  }\n  ... on EvidenceBoardPost {\n    reference\n    postId\n  }\n  ... on EvidenceFusionRun {\n    reference\n    runId\n  }\n  ... on EvidenceTask {\n    reference\n    taskId\n  }\n}\n\nfragment GoalVerificationRunsProof_goal on Goal {\n  verification {\n    __typename\n    ... on GoalVerificationRecord {\n      completion {\n        __typename\n        ... on GoalProofProven {\n          verdict {\n            verificationRunId\n            verificationRun {\n              __typename\n              ... on GoalVerificationReviewRun {\n                runId\n                ...GoalVerificationRunsRow_run\n              }\n              ... on GoalVerificationReviewRunUnavailable {\n                reason\n              }\n              ... on Node {\n                __isNode: __typename\n                id\n              }\n            }\n          }\n        }\n        ... on GoalProofRefuted {\n          verdict {\n            verificationRunId\n            verificationRun {\n              __typename\n              ... on GoalVerificationReviewRun {\n                runId\n                ...GoalVerificationRunsRow_run\n              }\n              ... on GoalVerificationReviewRunUnavailable {\n                reason\n              }\n              ... on Node {\n                __isNode: __typename\n                id\n              }\n            }\n          }\n        }\n        ... on GoalHumanConfirmed {\n          verdict {\n            verificationRunId\n            verificationRun {\n              __typename\n              ... on GoalVerificationReviewRun {\n                runId\n                ...GoalVerificationRunsRow_run\n              }\n              ... on GoalVerificationReviewRunUnavailable {\n                reason\n              }\n              ... on Node {\n                __isNode: __typename\n                id\n              }\n            }\n          }\n        }\n        ... on GoalStaleCriterion {\n          historicalCompletion {\n            __typename\n            ... on GoalHistoricalProofProven {\n              verdict {\n                verificationRunId\n                verificationRun {\n                  __typename\n                  ... on GoalVerificationReviewRun {\n                    runId\n                    ...GoalVerificationRunsRow_run\n                  }\n                  ... on GoalVerificationReviewRunUnavailable {\n                    reason\n                  }\n                  ... on Node {\n                    __isNode: __typename\n                    id\n                  }\n                }\n              }\n            }\n            ... on GoalProofRefuted {\n              verdict {\n                verificationRunId\n                verificationRun {\n                  __typename\n                  ... on GoalVerificationReviewRun {\n                    runId\n                    ...GoalVerificationRunsRow_run\n                  }\n                  ... on GoalVerificationReviewRunUnavailable {\n                    reason\n                  }\n                  ... on Node {\n                    __isNode: __typename\n                    id\n                  }\n                }\n              }\n            }\n            ... on GoalHistoricalHumanConfirmed {\n              verdict {\n                verificationRunId\n                verificationRun {\n                  __typename\n                  ... on GoalVerificationReviewRun {\n                    runId\n                    ...GoalVerificationRunsRow_run\n                  }\n                  ... on GoalVerificationReviewRunUnavailable {\n                    reason\n                  }\n                  ... on Node {\n                    __isNode: __typename\n                    id\n                  }\n                }\n              }\n            }\n          }\n        }\n      }\n    }\n  }\n}\n\nfragment GoalVerificationRunsRow_run on GoalVerificationReviewRun {\n  runId\n  authorityActor\n  state {\n    __typename\n    ... on GoalVerificationRunRunning {\n      running\n    }\n    ... on GoalVerificationRunCompleted {\n      evaluatorRuntime\n      evaluatedVerdict {\n        decision\n        reason\n      }\n      outcome {\n        __typename\n        ... on GoalVerificationOutcomeReviewed {\n          reviewed\n        }\n        ... on GoalVerificationOutcomeCommitted {\n          committed\n        }\n        ... on GoalVerificationOutcomeDeferred {\n          detail\n        }\n        ... on GoalVerificationOutcomeRaised {\n          detail\n        }\n        ... on GoalVerificationOutcomeSuperseded {\n          detail\n        }\n        ... on GoalVerificationOutcomeReviewCancelled {\n          detail\n        }\n      }\n    }\n  }\n}\n\nfragment GoalVerificationRunsSection_goal on Goal {\n  id\n}\n\nfragment GoalsTabCoreGoal_goal on Goal {\n  goalId\n  criterionRevision\n  title\n  measure {\n    __typename\n    ... on GoalCountMeasure {\n      noun\n      total\n    }\n    ... on GoalQuantityMeasure {\n      unit\n      direction\n      target\n    }\n    ... on GoalDoneWhenMeasure {\n      condition\n    }\n  }\n  procedure\n  dueDate\n  priority\n  phase {\n    kind\n    resumePhase\n  }\n  lastReviewNote\n  createdAt\n  updatedAt\n  criterionReview {\n    __typename\n    ... on GoalCriterionReviewViable {\n      reason\n    }\n    ... on GoalCriterionReviewNeedsRevision {\n      reason\n    }\n    ... on GoalCriterionReviewUnavailable {\n      detail\n    }\n    ... on GoalCriterionReviewExecutionUnknown {\n      detail\n    }\n    ... on GoalCriterionReviewPending {\n      detail\n    }\n    ... on GoalCriterionReviewDeferred {\n      detail\n    }\n    ... on GoalCriterionReviewUnchecked {\n      unchecked\n    }\n    ... on GoalCriterionReviewDispatching {\n      dispatching\n    }\n    ... on GoalCriterionReviewJudgmentPending {\n      judgmentPending\n    }\n    ... on GoalCriterionReviewSuperseded {\n      superseded\n    }\n  }\n  verification {\n    __typename\n    ... on GoalVerificationLedgerError {\n      detail\n    }\n    ... on GoalVerificationRecord {\n      completion {\n        __typename\n        ... on GoalCompletionIdle {\n          idle\n        }\n        ... on GoalProofPending {\n          requestId\n          requestedAt\n          criterion {\n            revision\n            title\n            procedure\n            measure {\n              __typename\n              ... on GoalCountMeasure {\n                noun\n                total\n              }\n              ... on GoalQuantityMeasure {\n                unit\n                direction\n                target\n              }\n              ... on GoalDoneWhenMeasure {\n                condition\n              }\n            }\n          }\n        }\n        ... on GoalProofProven {\n          verdict {\n            requestId\n            verificationRunId\n            actor\n            evidence {\n              __typename\n              ... on EvidenceArtifact {\n                reference\n              }\n              ... on EvidenceBoardPost {\n                reference\n              }\n              ... on EvidenceFusionRun {\n                reference\n              }\n              ... on EvidenceNote {\n                reference\n              }\n              ... on EvidenceTask {\n                reference\n              }\n              ... on EvidenceUnresolvable {\n                reference\n              }\n            }\n            recordedAt\n            criterion {\n              revision\n              title\n              procedure\n              measure {\n                __typename\n                ... on GoalCountMeasure {\n                  noun\n                  total\n                }\n                ... on GoalQuantityMeasure {\n                  unit\n                  direction\n                  target\n                }\n                ... on GoalDoneWhenMeasure {\n                  condition\n                }\n              }\n            }\n          }\n          timing {\n            __typename\n            ... on GoalConfirmationAwaitingTiming {\n              creationToProofSeconds\n              provenAt\n            }\n            ... on GoalConfirmationCompletedTiming {\n              creationToProofSeconds\n              proofToConfirmationSeconds\n            }\n          }\n        }\n        ... on GoalProofRefuted {\n          reason\n          verdict {\n            requestId\n            verificationRunId\n            actor\n            evidence {\n              __typename\n              ... on EvidenceArtifact {\n                reference\n              }\n              ... on EvidenceBoardPost {\n                reference\n              }\n              ... on EvidenceFusionRun {\n                reference\n              }\n              ... on EvidenceNote {\n                reference\n              }\n              ... on EvidenceTask {\n                reference\n              }\n              ... on EvidenceUnresolvable {\n                reference\n              }\n            }\n            recordedAt\n            criterion {\n              revision\n              title\n              procedure\n              measure {\n                __typename\n                ... on GoalCountMeasure {\n                  noun\n                  total\n                }\n                ... on GoalQuantityMeasure {\n                  unit\n                  direction\n                  target\n                }\n                ... on GoalDoneWhenMeasure {\n                  condition\n                }\n              }\n            }\n          }\n        }\n        ... on GoalHumanConfirmed {\n          operatorId\n          confirmedAt\n          verdict {\n            requestId\n            verificationRunId\n            actor\n            evidence {\n              __typename\n              ... on EvidenceArtifact {\n                reference\n              }\n              ... on EvidenceBoardPost {\n                reference\n              }\n              ... on EvidenceFusionRun {\n                reference\n              }\n              ... on EvidenceNote {\n                reference\n              }\n              ... on EvidenceTask {\n                reference\n              }\n              ... on EvidenceUnresolvable {\n                reference\n              }\n            }\n            recordedAt\n            criterion {\n              revision\n              title\n              procedure\n              measure {\n                __typename\n                ... on GoalCountMeasure {\n                  noun\n                  total\n                }\n                ... on GoalQuantityMeasure {\n                  unit\n                  direction\n                  target\n                }\n                ... on GoalDoneWhenMeasure {\n                  condition\n                }\n              }\n            }\n          }\n          timing {\n            __typename\n            ... on GoalConfirmationAwaitingTiming {\n              creationToProofSeconds\n              provenAt\n            }\n            ... on GoalConfirmationCompletedTiming {\n              creationToProofSeconds\n              proofToConfirmationSeconds\n            }\n          }\n        }\n        ... on GoalStaleCriterion {\n          historicalCompletion {\n            __typename\n            ... on GoalProofPending {\n              requestId\n              requestedAt\n              criterion {\n                revision\n                title\n                procedure\n                measure {\n                  __typename\n                  ... on GoalCountMeasure {\n                    noun\n                    total\n                  }\n                  ... on GoalQuantityMeasure {\n                    unit\n                    direction\n                    target\n                  }\n                  ... on GoalDoneWhenMeasure {\n                    condition\n                  }\n                }\n              }\n            }\n            ... on GoalHistoricalProofProven {\n              verdict {\n                requestId\n                verificationRunId\n                actor\n                evidence {\n                  __typename\n                  ... on EvidenceArtifact {\n                    reference\n                  }\n                  ... on EvidenceBoardPost {\n                    reference\n                  }\n                  ... on EvidenceFusionRun {\n                    reference\n                  }\n                  ... on EvidenceNote {\n                    reference\n                  }\n                  ... on EvidenceTask {\n                    reference\n                  }\n                  ... on EvidenceUnresolvable {\n                    reference\n                  }\n                }\n                recordedAt\n                criterion {\n                  revision\n                  title\n                  procedure\n                  measure {\n                    __typename\n                    ... on GoalCountMeasure {\n                      noun\n                      total\n                    }\n                    ... on GoalQuantityMeasure {\n                      unit\n                      direction\n                      target\n                    }\n                    ... on GoalDoneWhenMeasure {\n                      condition\n                    }\n                  }\n                }\n              }\n            }\n            ... on GoalProofRefuted {\n              reason\n              verdict {\n                requestId\n                verificationRunId\n                actor\n                evidence {\n                  __typename\n                  ... on EvidenceArtifact {\n                    reference\n                  }\n                  ... on EvidenceBoardPost {\n                    reference\n                  }\n                  ... on EvidenceFusionRun {\n                    reference\n                  }\n                  ... on EvidenceNote {\n                    reference\n                  }\n                  ... on EvidenceTask {\n                    reference\n                  }\n                  ... on EvidenceUnresolvable {\n                    reference\n                  }\n                }\n                recordedAt\n                criterion {\n                  revision\n                  title\n                  procedure\n                  measure {\n                    __typename\n                    ... on GoalCountMeasure {\n                      noun\n                      total\n                    }\n                    ... on GoalQuantityMeasure {\n                      unit\n                      direction\n                      target\n                    }\n                    ... on GoalDoneWhenMeasure {\n                      condition\n                    }\n                  }\n                }\n              }\n            }\n            ... on GoalHistoricalHumanConfirmed {\n              operatorId\n              confirmedAt\n              verdict {\n                requestId\n                verificationRunId\n                actor\n                evidence {\n                  __typename\n                  ... on EvidenceArtifact {\n                    reference\n                  }\n                  ... on EvidenceBoardPost {\n                    reference\n                  }\n                  ... on EvidenceFusionRun {\n                    reference\n                  }\n                  ... on EvidenceNote {\n                    reference\n                  }\n                  ... on EvidenceTask {\n                    reference\n                  }\n                  ... on EvidenceUnresolvable {\n                    reference\n                  }\n                }\n                recordedAt\n                criterion {\n                  revision\n                  title\n                  procedure\n                  measure {\n                    __typename\n                    ... on GoalCountMeasure {\n                      noun\n                      total\n                    }\n                    ... on GoalQuantityMeasure {\n                      unit\n                      direction\n                      target\n                    }\n                    ... on GoalDoneWhenMeasure {\n                      condition\n                    }\n                  }\n                }\n              }\n            }\n          }\n        }\n      }\n    }\n  }\n}\n\nfragment GoalsTabWorkGoal_goal on Goal {\n  linkedTaskSummary {\n    total\n  }\n  tasks {\n    id\n    taskId\n    title\n    priority\n    lifecycle {\n      __typename\n      ... on TaskAwaitingVerification {\n        assignee\n      }\n      ... on TaskClaimed {\n        assignee\n      }\n      ... on TaskDone {\n        assignee\n      }\n      ... on TaskInProgress {\n        assignee\n      }\n    }\n  }\n  pendingApprovalCount\n  activity {\n    __typename\n    ... on GoalActivityObserved {\n      source\n      lastActivityAt\n      stagnationSeconds\n    }\n    ... on GoalActivityUnavailable {\n      unavailable\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "9b517fb0bb6f1e83740c4df35074d425";

export default node;
