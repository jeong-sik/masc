/**
 * @generated SignedSource<<393ed643c19667ec3ea5a79b69bfc905>>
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
      readonly " $fragmentSpreads": FragmentRefs<"GoalEvidenceMeasurement_goal" | "GoalVerificationRunsList_goal" | "GoalVerificationRunsProof_goal" | "GoalsTabCoreGoal_goal">;
    }>;
  } | {
    readonly __typename: "GoalsSnapshot";
    readonly goals: ReadonlyArray<{
      readonly " $fragmentSpreads": FragmentRefs<"GoalEvidenceMeasurement_goal" | "GoalVerificationRunsList_goal" | "GoalVerificationRunsProof_goal" | "GoalsTabCoreGoal_goal" | "GoalsTabWorkGoal_goal">;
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
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "procedure",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "dueDate",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "priority",
  "storageKey": null
},
v8 = {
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
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "lastReviewNote",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAt",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "updatedAt",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalCriterionReview",
  "kind": "LinkedField",
  "name": "criterionReview",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "state",
      "storageKey": null
    },
    (v12/*:: as any*/),
    (v13/*:: as any*/)
  ],
  "storageKey": null
},
v15 = [
  (v13/*:: as any*/)
],
v16 = {
  "kind": "InlineFragment",
  "selections": (v15/*:: as any*/),
  "type": "GoalVerificationLedgerError",
  "abstractKey": null
},
v17 = {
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
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "requestId",
  "storageKey": null
},
v19 = {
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
    (v5/*:: as any*/),
    (v4/*:: as any*/)
  ],
  "storageKey": null
},
v20 = {
  "kind": "InlineFragment",
  "selections": [
    (v18/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "requestedAt",
      "storageKey": null
    },
    (v19/*:: as any*/)
  ],
  "type": "GoalProofPending",
  "abstractKey": null
},
v21 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "verificationRunId",
  "storageKey": null
},
v22 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "actor",
  "storageKey": null
},
v23 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "evidence",
  "storageKey": null
},
v24 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "recordedAt",
  "storageKey": null
},
v25 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalProofVerdict",
  "kind": "LinkedField",
  "name": "verdict",
  "plural": false,
  "selections": [
    (v18/*:: as any*/),
    (v21/*:: as any*/),
    (v22/*:: as any*/),
    (v23/*:: as any*/),
    (v24/*:: as any*/),
    (v19/*:: as any*/)
  ],
  "storageKey": null
},
v26 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalConfirmationTiming",
  "kind": "LinkedField",
  "name": "timing",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "stage",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "creationToProofSeconds",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "proofToConfirmationSeconds",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "provenAt",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v27 = {
  "kind": "InlineFragment",
  "selections": [
    (v12/*:: as any*/),
    (v25/*:: as any*/)
  ],
  "type": "GoalProofRefuted",
  "abstractKey": null
},
v28 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "operatorId",
  "storageKey": null
},
v29 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "confirmedAt",
  "storageKey": null
},
v30 = {
  "kind": "InlineDataFragmentSpread",
  "name": "GoalsTabCoreGoal_goal",
  "selections": [
    (v1/*:: as any*/),
    (v2/*:: as any*/),
    (v3/*:: as any*/),
    (v4/*:: as any*/),
    (v5/*:: as any*/),
    (v6/*:: as any*/),
    (v7/*:: as any*/),
    (v8/*:: as any*/),
    (v9/*:: as any*/),
    (v10/*:: as any*/),
    (v11/*:: as any*/),
    (v14/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "verification",
      "plural": false,
      "selections": [
        (v0/*:: as any*/),
        (v16/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": [
            (v1/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "concreteType": null,
              "kind": "LinkedField",
              "name": "completion",
              "plural": false,
              "selections": [
                (v0/*:: as any*/),
                (v17/*:: as any*/),
                (v20/*:: as any*/),
                {
                  "kind": "InlineFragment",
                  "selections": [
                    (v25/*:: as any*/),
                    (v26/*:: as any*/)
                  ],
                  "type": "GoalProofProven",
                  "abstractKey": null
                },
                (v27/*:: as any*/),
                {
                  "kind": "InlineFragment",
                  "selections": [
                    (v28/*:: as any*/),
                    (v29/*:: as any*/),
                    (v25/*:: as any*/),
                    (v26/*:: as any*/)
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
                        (v20/*:: as any*/),
                        {
                          "kind": "InlineFragment",
                          "selections": [
                            (v25/*:: as any*/)
                          ],
                          "type": "GoalProofProven",
                          "abstractKey": null
                        },
                        (v27/*:: as any*/),
                        {
                          "kind": "InlineFragment",
                          "selections": [
                            (v28/*:: as any*/),
                            (v29/*:: as any*/),
                            (v25/*:: as any*/)
                          ],
                          "type": "GoalHumanConfirmed",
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
v31 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "linkedTaskCount",
  "storageKey": null
},
v32 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "taskId",
  "storageKey": null
},
v33 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v34 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalLinkedTask",
  "kind": "LinkedField",
  "name": "linkedTasks",
  "plural": true,
  "selections": [
    (v32/*:: as any*/),
    (v3/*:: as any*/),
    (v33/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "assignee",
      "storageKey": null
    },
    (v7/*:: as any*/)
  ],
  "storageKey": null
},
v35 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "pendingApprovalCount",
  "storageKey": null
},
v36 = {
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
        }
      ],
      "type": "GoalActivityUnavailable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v37 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "GoalEvidenceMeasurement_goal"
},
v38 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "GoalVerificationRunsList_goal"
},
v39 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "GoalVerificationRunsProof_goal"
},
v40 = {
  "kind": "InlineFragment",
  "selections": [
    (v12/*:: as any*/),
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
        (v33/*:: as any*/),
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
v41 = {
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
v42 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runId",
  "storageKey": null
},
v43 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "authorityActor",
  "storageKey": null
},
v44 = {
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
            (v12/*:: as any*/)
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
              "selections": (v15/*:: as any*/),
              "type": "GoalVerificationOutcomeDeferred",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": (v15/*:: as any*/),
              "type": "GoalVerificationOutcomeRaised",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": (v15/*:: as any*/),
              "type": "GoalVerificationOutcomeSuperseded",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": (v15/*:: as any*/),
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
},
v45 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v46 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalProofVerdict",
  "kind": "LinkedField",
  "name": "verdict",
  "plural": false,
  "selections": [
    (v18/*:: as any*/),
    (v21/*:: as any*/),
    (v22/*:: as any*/),
    (v23/*:: as any*/),
    (v24/*:: as any*/),
    (v19/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "concreteType": "GoalVerificationReviewRun",
      "kind": "LinkedField",
      "name": "verificationRun",
      "plural": false,
      "selections": [
        (v42/*:: as any*/),
        (v43/*:: as any*/),
        (v44/*:: as any*/),
        (v45/*:: as any*/)
      ],
      "storageKey": null
    }
  ],
  "storageKey": null
},
v47 = {
  "kind": "InlineFragment",
  "selections": [
    (v12/*:: as any*/),
    (v46/*:: as any*/)
  ],
  "type": "GoalProofRefuted",
  "abstractKey": null
},
v48 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "verification",
  "plural": false,
  "selections": [
    (v0/*:: as any*/),
    (v16/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        (v1/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "concreteType": null,
          "kind": "LinkedField",
          "name": "completion",
          "plural": false,
          "selections": [
            (v0/*:: as any*/),
            (v17/*:: as any*/),
            (v20/*:: as any*/),
            {
              "kind": "InlineFragment",
              "selections": [
                (v46/*:: as any*/),
                (v26/*:: as any*/)
              ],
              "type": "GoalProofProven",
              "abstractKey": null
            },
            (v47/*:: as any*/),
            {
              "kind": "InlineFragment",
              "selections": [
                (v28/*:: as any*/),
                (v29/*:: as any*/),
                (v46/*:: as any*/),
                (v26/*:: as any*/)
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
                    (v20/*:: as any*/),
                    {
                      "kind": "InlineFragment",
                      "selections": [
                        (v46/*:: as any*/)
                      ],
                      "type": "GoalProofProven",
                      "abstractKey": null
                    },
                    (v47/*:: as any*/),
                    {
                      "kind": "InlineFragment",
                      "selections": [
                        (v28/*:: as any*/),
                        (v29/*:: as any*/),
                        (v46/*:: as any*/)
                      ],
                      "type": "GoalHumanConfirmed",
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
v49 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reference",
  "storageKey": null
},
v50 = {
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
        (v22/*:: as any*/),
        (v24/*:: as any*/),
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
                (v49/*:: as any*/),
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
                (v49/*:: as any*/),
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
                (v49/*:: as any*/),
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
                (v49/*:: as any*/),
                (v42/*:: as any*/)
              ],
              "type": "EvidenceFusionRun",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": [
                (v49/*:: as any*/),
                (v32/*:: as any*/)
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
      "selections": [
        (v12/*:: as any*/)
      ],
      "type": "GoalMeasurementUnavailable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v51 = [
  {
    "kind": "Literal",
    "name": "first",
    "value": 5
  }
],
v52 = {
  "alias": null,
  "args": (v51/*:: as any*/),
  "concreteType": "GoalVerificationReviewRunConnection",
  "kind": "LinkedField",
  "name": "verificationRuns",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "totalCount",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "GoalVerificationReviewRunEdge",
      "kind": "LinkedField",
      "name": "edges",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "concreteType": "GoalVerificationReviewRun",
          "kind": "LinkedField",
          "name": "node",
          "plural": false,
          "selections": [
            (v45/*:: as any*/),
            (v42/*:: as any*/),
            (v43/*:: as any*/),
            (v44/*:: as any*/),
            (v0/*:: as any*/)
          ],
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "cursor",
          "storageKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "PageInfo",
      "kind": "LinkedField",
      "name": "pageInfo",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "endCursor",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "hasNextPage",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "storageKey": "verificationRuns(first:5)"
},
v53 = {
  "alias": null,
  "args": (v51/*:: as any*/),
  "filters": null,
  "handle": "connection",
  "key": "GoalVerificationRunsList_verificationRuns",
  "kind": "LinkedHandle",
  "name": "verificationRuns"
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
                  (v30/*:: as any*/),
                  {
                    "kind": "InlineDataFragmentSpread",
                    "name": "GoalsTabWorkGoal_goal",
                    "selections": [
                      (v31/*:: as any*/),
                      (v34/*:: as any*/),
                      (v35/*:: as any*/),
                      (v36/*:: as any*/)
                    ],
                    "args": null,
                    "argumentDefinitions": []
                  },
                  (v37/*:: as any*/),
                  (v38/*:: as any*/),
                  (v39/*:: as any*/)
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
                  (v30/*:: as any*/),
                  (v37/*:: as any*/),
                  (v38/*:: as any*/),
                  (v39/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "GoalTaskLinksUnavailable",
            "abstractKey": null
          },
          (v40/*:: as any*/),
          (v41/*:: as any*/)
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
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/),
                  (v14/*:: as any*/),
                  (v48/*:: as any*/),
                  (v31/*:: as any*/),
                  (v34/*:: as any*/),
                  (v35/*:: as any*/),
                  (v36/*:: as any*/),
                  (v50/*:: as any*/),
                  (v52/*:: as any*/),
                  (v53/*:: as any*/),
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
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/),
                  (v14/*:: as any*/),
                  (v48/*:: as any*/),
                  (v50/*:: as any*/),
                  (v52/*:: as any*/),
                  (v53/*:: as any*/),
                  (v45/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "GoalTaskLinksUnavailable",
            "abstractKey": null
          },
          (v40/*:: as any*/),
          (v41/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "0ddd47a70084465b4b70fd0a2212ff45",
    "id": null,
    "metadata": {},
    "name": "GoalsTabGoalsQuery",
    "operationKind": "query",
    "text": "query GoalsTabGoalsQuery {\n  goals {\n    __typename\n    ... on GoalsSnapshot {\n      goals {\n        ...GoalsTabCoreGoal_goal\n        ...GoalsTabWorkGoal_goal\n        ...GoalEvidenceMeasurement_goal\n        ...GoalVerificationRunsList_goal\n        ...GoalVerificationRunsProof_goal\n        id\n      }\n    }\n    ... on GoalTaskLinksUnavailable {\n      goals {\n        ...GoalsTabCoreGoal_goal\n        ...GoalEvidenceMeasurement_goal\n        ...GoalVerificationRunsList_goal\n        ...GoalVerificationRunsProof_goal\n        id\n      }\n    }\n    ... on GoalStoreUnavailable {\n      reason\n      field\n      file\n      mirror {\n        status\n        goalCount\n      }\n      resetStep\n    }\n    ... on ApprovalQueueUnavailable {\n      title\n      operatorDetail\n    }\n  }\n}\n\nfragment GoalEvidenceMeasurement_goal on Goal {\n  measurement {\n    __typename\n    ... on GoalMeasurementReported {\n      criterionRevision\n      observedValue\n      actor\n      recordedAt\n      evidence {\n        __typename\n        ...GoalEvidenceReference_evidence\n      }\n    }\n    ... on GoalMeasurementNotRecorded {\n      criterionRevision\n    }\n    ... on GoalMeasurementUnavailable {\n      reason\n    }\n  }\n}\n\nfragment GoalEvidenceReference_evidence on EvidenceReference {\n  __isEvidenceReference: __typename\n  __typename\n  ... on EvidenceArtifact {\n    reference\n    path\n  }\n  ... on EvidenceNote {\n    reference\n    text\n  }\n  ... on EvidenceBoardPost {\n    reference\n    postId\n  }\n  ... on EvidenceFusionRun {\n    reference\n    runId\n  }\n  ... on EvidenceTask {\n    reference\n    taskId\n  }\n}\n\nfragment GoalVerificationRunsList_goal on Goal {\n  verificationRuns(first: 5) {\n    totalCount\n    edges {\n      node {\n        id\n        ...GoalVerificationRunsRow_run\n        __typename\n      }\n      cursor\n    }\n    pageInfo {\n      endCursor\n      hasNextPage\n    }\n  }\n  id\n}\n\nfragment GoalVerificationRunsProof_goal on Goal {\n  verification {\n    __typename\n    ... on GoalVerificationRecord {\n      completion {\n        __typename\n        ... on GoalProofProven {\n          verdict {\n            verificationRun {\n              ...GoalVerificationRunsRow_run\n              id\n            }\n          }\n        }\n        ... on GoalProofRefuted {\n          verdict {\n            verificationRun {\n              ...GoalVerificationRunsRow_run\n              id\n            }\n          }\n        }\n        ... on GoalHumanConfirmed {\n          verdict {\n            verificationRun {\n              ...GoalVerificationRunsRow_run\n              id\n            }\n          }\n        }\n        ... on GoalStaleCriterion {\n          historicalCompletion {\n            __typename\n            ... on GoalProofProven {\n              verdict {\n                verificationRun {\n                  ...GoalVerificationRunsRow_run\n                  id\n                }\n              }\n            }\n            ... on GoalProofRefuted {\n              verdict {\n                verificationRun {\n                  ...GoalVerificationRunsRow_run\n                  id\n                }\n              }\n            }\n            ... on GoalHumanConfirmed {\n              verdict {\n                verificationRun {\n                  ...GoalVerificationRunsRow_run\n                  id\n                }\n              }\n            }\n          }\n        }\n      }\n    }\n  }\n}\n\nfragment GoalVerificationRunsRow_run on GoalVerificationReviewRun {\n  runId\n  authorityActor\n  state {\n    __typename\n    ... on GoalVerificationRunRunning {\n      running\n    }\n    ... on GoalVerificationRunCompleted {\n      evaluatorRuntime\n      evaluatedVerdict {\n        decision\n        reason\n      }\n      outcome {\n        __typename\n        ... on GoalVerificationOutcomeReviewed {\n          reviewed\n        }\n        ... on GoalVerificationOutcomeCommitted {\n          committed\n        }\n        ... on GoalVerificationOutcomeDeferred {\n          detail\n        }\n        ... on GoalVerificationOutcomeRaised {\n          detail\n        }\n        ... on GoalVerificationOutcomeSuperseded {\n          detail\n        }\n        ... on GoalVerificationOutcomeReviewCancelled {\n          detail\n        }\n      }\n    }\n  }\n}\n\nfragment GoalsTabCoreGoal_goal on Goal {\n  goalId\n  criterionRevision\n  title\n  measure {\n    __typename\n    ... on GoalCountMeasure {\n      noun\n      total\n    }\n    ... on GoalQuantityMeasure {\n      unit\n      direction\n      target\n    }\n    ... on GoalDoneWhenMeasure {\n      condition\n    }\n  }\n  procedure\n  dueDate\n  priority\n  phase {\n    kind\n    resumePhase\n  }\n  lastReviewNote\n  createdAt\n  updatedAt\n  criterionReview {\n    state\n    reason\n    detail\n  }\n  verification {\n    __typename\n    ... on GoalVerificationLedgerError {\n      detail\n    }\n    ... on GoalVerificationRecord {\n      goalId\n      completion {\n        __typename\n        ... on GoalCompletionIdle {\n          idle\n        }\n        ... on GoalProofPending {\n          requestId\n          requestedAt\n          criterion {\n            revision\n            title\n            procedure\n            measure {\n              __typename\n              ... on GoalCountMeasure {\n                noun\n                total\n              }\n              ... on GoalQuantityMeasure {\n                unit\n                direction\n                target\n              }\n              ... on GoalDoneWhenMeasure {\n                condition\n              }\n            }\n          }\n        }\n        ... on GoalProofProven {\n          verdict {\n            requestId\n            verificationRunId\n            actor\n            evidence\n            recordedAt\n            criterion {\n              revision\n              title\n              procedure\n              measure {\n                __typename\n                ... on GoalCountMeasure {\n                  noun\n                  total\n                }\n                ... on GoalQuantityMeasure {\n                  unit\n                  direction\n                  target\n                }\n                ... on GoalDoneWhenMeasure {\n                  condition\n                }\n              }\n            }\n          }\n          timing {\n            stage\n            creationToProofSeconds\n            proofToConfirmationSeconds\n            provenAt\n          }\n        }\n        ... on GoalProofRefuted {\n          reason\n          verdict {\n            requestId\n            verificationRunId\n            actor\n            evidence\n            recordedAt\n            criterion {\n              revision\n              title\n              procedure\n              measure {\n                __typename\n                ... on GoalCountMeasure {\n                  noun\n                  total\n                }\n                ... on GoalQuantityMeasure {\n                  unit\n                  direction\n                  target\n                }\n                ... on GoalDoneWhenMeasure {\n                  condition\n                }\n              }\n            }\n          }\n        }\n        ... on GoalHumanConfirmed {\n          operatorId\n          confirmedAt\n          verdict {\n            requestId\n            verificationRunId\n            actor\n            evidence\n            recordedAt\n            criterion {\n              revision\n              title\n              procedure\n              measure {\n                __typename\n                ... on GoalCountMeasure {\n                  noun\n                  total\n                }\n                ... on GoalQuantityMeasure {\n                  unit\n                  direction\n                  target\n                }\n                ... on GoalDoneWhenMeasure {\n                  condition\n                }\n              }\n            }\n          }\n          timing {\n            stage\n            creationToProofSeconds\n            proofToConfirmationSeconds\n            provenAt\n          }\n        }\n        ... on GoalStaleCriterion {\n          historicalCompletion {\n            __typename\n            ... on GoalProofPending {\n              requestId\n              requestedAt\n              criterion {\n                revision\n                title\n                procedure\n                measure {\n                  __typename\n                  ... on GoalCountMeasure {\n                    noun\n                    total\n                  }\n                  ... on GoalQuantityMeasure {\n                    unit\n                    direction\n                    target\n                  }\n                  ... on GoalDoneWhenMeasure {\n                    condition\n                  }\n                }\n              }\n            }\n            ... on GoalProofProven {\n              verdict {\n                requestId\n                verificationRunId\n                actor\n                evidence\n                recordedAt\n                criterion {\n                  revision\n                  title\n                  procedure\n                  measure {\n                    __typename\n                    ... on GoalCountMeasure {\n                      noun\n                      total\n                    }\n                    ... on GoalQuantityMeasure {\n                      unit\n                      direction\n                      target\n                    }\n                    ... on GoalDoneWhenMeasure {\n                      condition\n                    }\n                  }\n                }\n              }\n            }\n            ... on GoalProofRefuted {\n              reason\n              verdict {\n                requestId\n                verificationRunId\n                actor\n                evidence\n                recordedAt\n                criterion {\n                  revision\n                  title\n                  procedure\n                  measure {\n                    __typename\n                    ... on GoalCountMeasure {\n                      noun\n                      total\n                    }\n                    ... on GoalQuantityMeasure {\n                      unit\n                      direction\n                      target\n                    }\n                    ... on GoalDoneWhenMeasure {\n                      condition\n                    }\n                  }\n                }\n              }\n            }\n            ... on GoalHumanConfirmed {\n              operatorId\n              confirmedAt\n              verdict {\n                requestId\n                verificationRunId\n                actor\n                evidence\n                recordedAt\n                criterion {\n                  revision\n                  title\n                  procedure\n                  measure {\n                    __typename\n                    ... on GoalCountMeasure {\n                      noun\n                      total\n                    }\n                    ... on GoalQuantityMeasure {\n                      unit\n                      direction\n                      target\n                    }\n                    ... on GoalDoneWhenMeasure {\n                      condition\n                    }\n                  }\n                }\n              }\n            }\n          }\n        }\n      }\n    }\n  }\n}\n\nfragment GoalsTabWorkGoal_goal on Goal {\n  linkedTaskCount\n  linkedTasks {\n    taskId\n    title\n    status\n    assignee\n    priority\n  }\n  pendingApprovalCount\n  activity {\n    __typename\n    ... on GoalActivityObserved {\n      source\n      lastActivityAt\n      stagnationSeconds\n    }\n    ... on GoalActivityUnavailable {\n      unavailable\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "40c87ef5b64203388d986cc11ec0c8ea";

export default node;
