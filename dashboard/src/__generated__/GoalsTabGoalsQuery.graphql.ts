/**
 * @generated SignedSource<<4bdeb7261a3436b48f46285187111c93>>
 * @relayHash 25b5277708bc5fd23124351af171d07d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID e9bd3366a2eed2a42f50a5ece35e30d34a5f5626f3819b023234014d801e23b4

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
v6 = {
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
v7 = {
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
},
v8 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "measure",
  "plural": false,
  "selections": [
    {
      "kind": "InlineDataFragmentSpread",
      "name": "GoalsTabMeasure_measure",
      "selections": [
        (v0/*:: as any*/),
        (v5/*:: as any*/),
        (v6/*:: as any*/),
        (v7/*:: as any*/)
      ],
      "args": null,
      "argumentDefinitions": ([]/*:: as any*/)
    }
  ],
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "procedure",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "dueDate",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "priority",
  "storageKey": null
},
v12 = {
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
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "lastReviewNote",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAt",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "updatedAt",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v17 = [
  (v16/*:: as any*/)
],
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v19 = [
  (v18/*:: as any*/)
],
v20 = {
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
      "selections": (v17/*:: as any*/),
      "type": "GoalCriterionReviewViable",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v17/*:: as any*/),
      "type": "GoalCriterionReviewNeedsRevision",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v19/*:: as any*/),
      "type": "GoalCriterionReviewUnavailable",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v19/*:: as any*/),
      "type": "GoalCriterionReviewExecutionUnknown",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v19/*:: as any*/),
      "type": "GoalCriterionReviewPending",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v19/*:: as any*/),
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
v21 = {
  "kind": "InlineFragment",
  "selections": (v19/*:: as any*/),
  "type": "GoalVerificationLedgerError",
  "abstractKey": null
},
v22 = {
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
v23 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "requestId",
  "storageKey": null
},
v24 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "requestedAt",
  "storageKey": null
},
v25 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
},
v26 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalCriterion",
  "kind": "LinkedField",
  "name": "criterion",
  "plural": false,
  "selections": [
    {
      "kind": "InlineDataFragmentSpread",
      "name": "GoalsTabCriterion_criterion",
      "selections": [
        (v25/*:: as any*/),
        (v3/*:: as any*/),
        (v9/*:: as any*/),
        (v8/*:: as any*/)
      ],
      "args": null,
      "argumentDefinitions": ([]/*:: as any*/)
    }
  ],
  "storageKey": null
},
v27 = {
  "kind": "InlineFragment",
  "selections": [
    (v23/*:: as any*/),
    (v24/*:: as any*/),
    (v26/*:: as any*/)
  ],
  "type": "GoalProofPending",
  "abstractKey": null
},
v28 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "verificationRunId",
  "storageKey": null
},
v29 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "actor",
  "storageKey": null
},
v30 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reference",
  "storageKey": null
},
v31 = [
  (v30/*:: as any*/)
],
v32 = {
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
      "selections": (v31/*:: as any*/),
      "type": "EvidenceArtifact",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v31/*:: as any*/),
      "type": "EvidenceBoardPost",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v31/*:: as any*/),
      "type": "EvidenceFusionRun",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v31/*:: as any*/),
      "type": "EvidenceNote",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v31/*:: as any*/),
      "type": "EvidenceTask",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v31/*:: as any*/),
      "type": "EvidenceUnresolvable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v33 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "recordedAt",
  "storageKey": null
},
v34 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalProofVerdict",
  "kind": "LinkedField",
  "name": "verdict",
  "plural": false,
  "selections": [
    {
      "kind": "InlineDataFragmentSpread",
      "name": "GoalsTabProofVerdict_verdict",
      "selections": [
        (v23/*:: as any*/),
        (v28/*:: as any*/),
        (v29/*:: as any*/),
        (v32/*:: as any*/),
        (v33/*:: as any*/),
        (v26/*:: as any*/)
      ],
      "args": null,
      "argumentDefinitions": ([]/*:: as any*/)
    }
  ],
  "storageKey": null
},
v35 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "creationToProofSeconds",
  "storageKey": null
},
v36 = {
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
        (v35/*:: as any*/),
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
        (v35/*:: as any*/),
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
v37 = {
  "kind": "InlineFragment",
  "selections": [
    (v16/*:: as any*/),
    (v34/*:: as any*/)
  ],
  "type": "GoalProofRefuted",
  "abstractKey": null
},
v38 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "operatorId",
  "storageKey": null
},
v39 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "confirmedAt",
  "storageKey": null
},
v40 = {
  "kind": "InlineDataFragmentSpread",
  "name": "GoalsTabCoreGoal_goal",
  "selections": [
    (v1/*:: as any*/),
    (v2/*:: as any*/),
    (v3/*:: as any*/),
    (v8/*:: as any*/),
    (v9/*:: as any*/),
    (v10/*:: as any*/),
    (v11/*:: as any*/),
    (v12/*:: as any*/),
    (v13/*:: as any*/),
    (v14/*:: as any*/),
    (v15/*:: as any*/),
    (v20/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "verification",
      "plural": false,
      "selections": [
        (v0/*:: as any*/),
        (v21/*:: as any*/),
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
                (v22/*:: as any*/),
                (v27/*:: as any*/),
                {
                  "kind": "InlineFragment",
                  "selections": [
                    (v34/*:: as any*/),
                    (v36/*:: as any*/)
                  ],
                  "type": "GoalProofProven",
                  "abstractKey": null
                },
                (v37/*:: as any*/),
                {
                  "kind": "InlineFragment",
                  "selections": [
                    (v38/*:: as any*/),
                    (v39/*:: as any*/),
                    (v34/*:: as any*/),
                    (v36/*:: as any*/)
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
                        (v27/*:: as any*/),
                        {
                          "kind": "InlineFragment",
                          "selections": [
                            (v34/*:: as any*/)
                          ],
                          "type": "GoalHistoricalProofProven",
                          "abstractKey": null
                        },
                        (v37/*:: as any*/),
                        {
                          "kind": "InlineFragment",
                          "selections": [
                            (v38/*:: as any*/),
                            (v39/*:: as any*/),
                            (v34/*:: as any*/)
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
v41 = {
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
v42 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v43 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "taskId",
  "storageKey": null
},
v44 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "assignee",
    "storageKey": null
  }
],
v45 = {
  "alias": null,
  "args": null,
  "concreteType": "Task",
  "kind": "LinkedField",
  "name": "tasks",
  "plural": true,
  "selections": [
    (v42/*:: as any*/),
    (v43/*:: as any*/),
    (v3/*:: as any*/),
    (v11/*:: as any*/),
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
          "selections": (v44/*:: as any*/),
          "type": "TaskAwaitingVerification",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v44/*:: as any*/),
          "type": "TaskClaimed",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v44/*:: as any*/),
          "type": "TaskDone",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v44/*:: as any*/),
          "type": "TaskInProgress",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "storageKey": null
},
v46 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "pendingApprovalCount",
  "storageKey": null
},
v47 = {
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
        (v18/*:: as any*/)
      ],
      "type": "GoalActivityUnavailable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v48 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "GoalEvidenceMeasurement_goal"
},
v49 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "GoalVerificationRunsSection_goal"
},
v50 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "GoalVerificationRunsProof_goal"
},
v51 = {
  "kind": "InlineFragment",
  "selections": [
    (v16/*:: as any*/),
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
v52 = {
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
v53 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "measure",
  "plural": false,
  "selections": [
    (v0/*:: as any*/),
    {
      "kind": "TypeDiscriminator",
      "abstractKey": "__isGoalMeasure"
    },
    (v5/*:: as any*/),
    (v6/*:: as any*/),
    (v7/*:: as any*/)
  ],
  "storageKey": null
},
v54 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalCriterion",
  "kind": "LinkedField",
  "name": "criterion",
  "plural": false,
  "selections": [
    (v25/*:: as any*/),
    (v3/*:: as any*/),
    (v9/*:: as any*/),
    (v53/*:: as any*/)
  ],
  "storageKey": null
},
v55 = {
  "kind": "InlineFragment",
  "selections": [
    (v23/*:: as any*/),
    (v24/*:: as any*/),
    (v54/*:: as any*/)
  ],
  "type": "GoalProofPending",
  "abstractKey": null
},
v56 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runId",
  "storageKey": null
},
v57 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalProofVerdict",
  "kind": "LinkedField",
  "name": "verdict",
  "plural": false,
  "selections": [
    (v23/*:: as any*/),
    (v28/*:: as any*/),
    (v29/*:: as any*/),
    (v32/*:: as any*/),
    (v33/*:: as any*/),
    (v54/*:: as any*/),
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
            (v56/*:: as any*/),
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
                        (v16/*:: as any*/)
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
                          "selections": (v19/*:: as any*/),
                          "type": "GoalVerificationOutcomeDeferred",
                          "abstractKey": null
                        },
                        {
                          "kind": "InlineFragment",
                          "selections": (v19/*:: as any*/),
                          "type": "GoalVerificationOutcomeRaised",
                          "abstractKey": null
                        },
                        {
                          "kind": "InlineFragment",
                          "selections": (v19/*:: as any*/),
                          "type": "GoalVerificationOutcomeSuperseded",
                          "abstractKey": null
                        },
                        {
                          "kind": "InlineFragment",
                          "selections": (v19/*:: as any*/),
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
          "selections": (v17/*:: as any*/),
          "type": "GoalVerificationReviewRunUnavailable",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            (v42/*:: as any*/)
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
v58 = {
  "kind": "InlineFragment",
  "selections": [
    (v16/*:: as any*/),
    (v57/*:: as any*/)
  ],
  "type": "GoalProofRefuted",
  "abstractKey": null
},
v59 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "verification",
  "plural": false,
  "selections": [
    (v0/*:: as any*/),
    (v21/*:: as any*/),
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
            (v22/*:: as any*/),
            (v55/*:: as any*/),
            {
              "kind": "InlineFragment",
              "selections": [
                (v57/*:: as any*/),
                (v36/*:: as any*/)
              ],
              "type": "GoalProofProven",
              "abstractKey": null
            },
            (v58/*:: as any*/),
            {
              "kind": "InlineFragment",
              "selections": [
                (v38/*:: as any*/),
                (v39/*:: as any*/),
                (v57/*:: as any*/),
                (v36/*:: as any*/)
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
                    (v55/*:: as any*/),
                    {
                      "kind": "InlineFragment",
                      "selections": [
                        (v57/*:: as any*/)
                      ],
                      "type": "GoalHistoricalProofProven",
                      "abstractKey": null
                    },
                    (v58/*:: as any*/),
                    {
                      "kind": "InlineFragment",
                      "selections": [
                        (v38/*:: as any*/),
                        (v39/*:: as any*/),
                        (v57/*:: as any*/)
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
v60 = {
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
        (v29/*:: as any*/),
        (v33/*:: as any*/),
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
                (v30/*:: as any*/),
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
                (v30/*:: as any*/),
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
                (v30/*:: as any*/),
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
                (v30/*:: as any*/),
                (v56/*:: as any*/)
              ],
              "type": "EvidenceFusionRun",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": [
                (v30/*:: as any*/),
                (v43/*:: as any*/)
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
      "selections": (v19/*:: as any*/),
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
                  (v40/*:: as any*/),
                  {
                    "kind": "InlineDataFragmentSpread",
                    "name": "GoalsTabWorkGoal_goal",
                    "selections": [
                      (v41/*:: as any*/),
                      (v45/*:: as any*/),
                      (v46/*:: as any*/),
                      (v47/*:: as any*/)
                    ],
                    "args": null,
                    "argumentDefinitions": []
                  },
                  (v48/*:: as any*/),
                  (v49/*:: as any*/),
                  (v50/*:: as any*/)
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
                  (v40/*:: as any*/),
                  (v48/*:: as any*/),
                  (v49/*:: as any*/),
                  (v50/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "GoalTaskLinksUnavailable",
            "abstractKey": null
          },
          (v51/*:: as any*/),
          (v52/*:: as any*/)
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
                  (v53/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/),
                  (v12/*:: as any*/),
                  (v13/*:: as any*/),
                  (v14/*:: as any*/),
                  (v15/*:: as any*/),
                  (v20/*:: as any*/),
                  (v59/*:: as any*/),
                  (v41/*:: as any*/),
                  (v45/*:: as any*/),
                  (v46/*:: as any*/),
                  (v47/*:: as any*/),
                  (v60/*:: as any*/),
                  (v42/*:: as any*/)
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
                  (v53/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/),
                  (v12/*:: as any*/),
                  (v13/*:: as any*/),
                  (v14/*:: as any*/),
                  (v15/*:: as any*/),
                  (v20/*:: as any*/),
                  (v59/*:: as any*/),
                  (v60/*:: as any*/),
                  (v42/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "GoalTaskLinksUnavailable",
            "abstractKey": null
          },
          (v51/*:: as any*/),
          (v52/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "id": "e9bd3366a2eed2a42f50a5ece35e30d34a5f5626f3819b023234014d801e23b4",
    "metadata": {},
    "name": "GoalsTabGoalsQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "9b517fb0bb6f1e83740c4df35074d425";

export default node;
