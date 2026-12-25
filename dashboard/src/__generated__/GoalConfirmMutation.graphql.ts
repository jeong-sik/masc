/**
 * @generated SignedSource<<85eb0db72d06b1245e7f0912e784ee4c>>
 * @relayHash 6ba35df946a88185c003270f375e8b4f
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 66ff9e6a01794dada7701db7f83ed04f030f3a69a02f54d2088868fb3b8034df

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type ConfirmGoalInput = {
  criterionRevision: string;
  goalId: string;
  requestId: string;
  verificationRunId: string;
};
export type GoalConfirmMutation$variables = {
  input: ConfirmGoalInput;
};
export type GoalConfirmMutation$data = {
  readonly confirmGoal: {
    readonly __typename: "GoalConfirmationFailed";
    readonly detail: string;
  } | {
    readonly __typename: "GoalConfirmed";
    readonly goal: {
      readonly " $fragmentSpreads": FragmentRefs<"GoalConfirm_goal" | "GoalVerificationRunsProof_goal" | "GoalsTabCoreGoal_goal">;
    };
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type GoalConfirmMutation = {
  response: GoalConfirmMutation$data;
  variables: GoalConfirmMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "input"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "input",
    "variableName": "input"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "goalId",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "criterionRevision",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v6 = {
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
v7 = {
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
v8 = {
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
v9 = {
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
        (v2/*:: as any*/),
        (v6/*:: as any*/),
        (v7/*:: as any*/),
        (v8/*:: as any*/)
      ],
      "args": null,
      "argumentDefinitions": ([]/*:: as any*/)
    }
  ],
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "procedure",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "dueDate",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "priority",
  "storageKey": null
},
v13 = {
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
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "lastReviewNote",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAt",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "updatedAt",
  "storageKey": null
},
v17 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v18 = [
  (v17/*:: as any*/)
],
v19 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v20 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "criterionReview",
  "plural": false,
  "selections": [
    (v2/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": (v18/*:: as any*/),
      "type": "GoalCriterionReviewViable",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v18/*:: as any*/),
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
        (v5/*:: as any*/),
        (v10/*:: as any*/),
        (v9/*:: as any*/)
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
v30 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reference",
    "storageKey": null
  }
],
v31 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "evidence",
  "plural": false,
  "selections": [
    (v2/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": (v30/*:: as any*/),
      "type": "EvidenceArtifact",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v30/*:: as any*/),
      "type": "EvidenceBoardPost",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v30/*:: as any*/),
      "type": "EvidenceNote",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v30/*:: as any*/),
      "type": "EvidenceTask",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v30/*:: as any*/),
      "type": "EvidenceUnresolvable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v32 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "recordedAt",
  "storageKey": null
},
v33 = {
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
        (v31/*:: as any*/),
        (v32/*:: as any*/),
        (v26/*:: as any*/)
      ],
      "args": null,
      "argumentDefinitions": ([]/*:: as any*/)
    }
  ],
  "storageKey": null
},
v34 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "creationToProofSeconds",
  "storageKey": null
},
v35 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "timing",
  "plural": false,
  "selections": [
    (v2/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        (v34/*:: as any*/),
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
        (v34/*:: as any*/),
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
v36 = {
  "kind": "InlineFragment",
  "selections": [
    (v17/*:: as any*/),
    (v33/*:: as any*/)
  ],
  "type": "GoalProofRefuted",
  "abstractKey": null
},
v37 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "operatorId",
  "storageKey": null
},
v38 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "confirmedAt",
  "storageKey": null
},
v39 = {
  "kind": "InlineFragment",
  "selections": (v19/*:: as any*/),
  "type": "GoalConfirmationFailed",
  "abstractKey": null
},
v40 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "measure",
  "plural": false,
  "selections": [
    (v2/*:: as any*/),
    {
      "kind": "TypeDiscriminator",
      "abstractKey": "__isGoalMeasure"
    },
    (v6/*:: as any*/),
    (v7/*:: as any*/),
    (v8/*:: as any*/)
  ],
  "storageKey": null
},
v41 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalCriterion",
  "kind": "LinkedField",
  "name": "criterion",
  "plural": false,
  "selections": [
    (v25/*:: as any*/),
    (v5/*:: as any*/),
    (v10/*:: as any*/),
    (v40/*:: as any*/)
  ],
  "storageKey": null
},
v42 = {
  "kind": "InlineFragment",
  "selections": [
    (v23/*:: as any*/),
    (v24/*:: as any*/),
    (v41/*:: as any*/)
  ],
  "type": "GoalProofPending",
  "abstractKey": null
},
v43 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v44 = {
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
    (v31/*:: as any*/),
    (v32/*:: as any*/),
    (v41/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "verificationRun",
      "plural": false,
      "selections": [
        (v2/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "runId",
              "storageKey": null
            },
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
                (v2/*:: as any*/),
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
                        (v17/*:: as any*/)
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
                        (v2/*:: as any*/),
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
          "selections": (v18/*:: as any*/),
          "type": "GoalVerificationReviewRunUnavailable",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            (v43/*:: as any*/)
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
v45 = {
  "kind": "InlineFragment",
  "selections": [
    (v17/*:: as any*/),
    (v44/*:: as any*/)
  ],
  "type": "GoalProofRefuted",
  "abstractKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "GoalConfirmMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "confirmGoal",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "Goal",
                "kind": "LinkedField",
                "name": "goal",
                "plural": false,
                "selections": [
                  {
                    "kind": "InlineDataFragmentSpread",
                    "name": "GoalsTabCoreGoal_goal",
                    "selections": [
                      (v3/*:: as any*/),
                      (v4/*:: as any*/),
                      (v5/*:: as any*/),
                      (v9/*:: as any*/),
                      (v10/*:: as any*/),
                      (v11/*:: as any*/),
                      (v12/*:: as any*/),
                      (v13/*:: as any*/),
                      (v14/*:: as any*/),
                      (v15/*:: as any*/),
                      (v16/*:: as any*/),
                      (v20/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": null,
                        "kind": "LinkedField",
                        "name": "verification",
                        "plural": false,
                        "selections": [
                          (v2/*:: as any*/),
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
                                  (v2/*:: as any*/),
                                  (v22/*:: as any*/),
                                  (v27/*:: as any*/),
                                  {
                                    "kind": "InlineFragment",
                                    "selections": [
                                      (v33/*:: as any*/),
                                      (v35/*:: as any*/)
                                    ],
                                    "type": "GoalProofProven",
                                    "abstractKey": null
                                  },
                                  (v36/*:: as any*/),
                                  {
                                    "kind": "InlineFragment",
                                    "selections": [
                                      (v37/*:: as any*/),
                                      (v38/*:: as any*/),
                                      (v33/*:: as any*/),
                                      (v35/*:: as any*/)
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
                                          (v2/*:: as any*/),
                                          (v27/*:: as any*/),
                                          {
                                            "kind": "InlineFragment",
                                            "selections": [
                                              (v33/*:: as any*/)
                                            ],
                                            "type": "GoalHistoricalProofProven",
                                            "abstractKey": null
                                          },
                                          (v36/*:: as any*/),
                                          {
                                            "kind": "InlineFragment",
                                            "selections": [
                                              (v37/*:: as any*/),
                                              (v38/*:: as any*/),
                                              (v33/*:: as any*/)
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
                    "argumentDefinitions": []
                  },
                  {
                    "args": null,
                    "kind": "FragmentSpread",
                    "name": "GoalConfirm_goal"
                  },
                  {
                    "args": null,
                    "kind": "FragmentSpread",
                    "name": "GoalVerificationRunsProof_goal"
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "GoalConfirmed",
            "abstractKey": null
          },
          (v39/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "GoalConfirmMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "confirmGoal",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "Goal",
                "kind": "LinkedField",
                "name": "goal",
                "plural": false,
                "selections": [
                  (v3/*:: as any*/),
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v40/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/),
                  (v12/*:: as any*/),
                  (v13/*:: as any*/),
                  (v14/*:: as any*/),
                  (v15/*:: as any*/),
                  (v16/*:: as any*/),
                  (v20/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "verification",
                    "plural": false,
                    "selections": [
                      (v2/*:: as any*/),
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
                              (v2/*:: as any*/),
                              (v22/*:: as any*/),
                              (v42/*:: as any*/),
                              {
                                "kind": "InlineFragment",
                                "selections": [
                                  (v44/*:: as any*/),
                                  (v35/*:: as any*/)
                                ],
                                "type": "GoalProofProven",
                                "abstractKey": null
                              },
                              (v45/*:: as any*/),
                              {
                                "kind": "InlineFragment",
                                "selections": [
                                  (v37/*:: as any*/),
                                  (v38/*:: as any*/),
                                  (v44/*:: as any*/),
                                  (v35/*:: as any*/)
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
                                      (v2/*:: as any*/),
                                      (v42/*:: as any*/),
                                      {
                                        "kind": "InlineFragment",
                                        "selections": [
                                          (v44/*:: as any*/)
                                        ],
                                        "type": "GoalHistoricalProofProven",
                                        "abstractKey": null
                                      },
                                      (v45/*:: as any*/),
                                      {
                                        "kind": "InlineFragment",
                                        "selections": [
                                          (v37/*:: as any*/),
                                          (v38/*:: as any*/),
                                          (v44/*:: as any*/)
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
                  (v43/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "GoalConfirmed",
            "abstractKey": null
          },
          (v39/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "6ba35df946a88185c003270f375e8b4f",
    "id": "66ff9e6a01794dada7701db7f83ed04f030f3a69a02f54d2088868fb3b8034df",
    "metadata": {},
    "name": "GoalConfirmMutation",
    "operationKind": "mutation",
    "text": "mutation GoalConfirmMutation(\n  $input: ConfirmGoalInput!\n) {\n  confirmGoal(input: $input) {\n    __typename\n    ... on GoalConfirmed {\n      goal {\n        ...GoalsTabCoreGoal_goal\n        ...GoalConfirm_goal\n        ...GoalVerificationRunsProof_goal\n        id\n      }\n    }\n    ... on GoalConfirmationFailed {\n      detail\n    }\n  }\n}\n\nfragment GoalConfirmProof_verdict on GoalProofVerdict {\n  requestId\n  verificationRunId\n  criterion {\n    revision\n  }\n  actor\n  recordedAt\n  evidence {\n    __typename\n    ... on EvidenceArtifact {\n      reference\n    }\n    ... on EvidenceBoardPost {\n      reference\n    }\n    ... on EvidenceNote {\n      reference\n    }\n    ... on EvidenceTask {\n      reference\n    }\n    ... on EvidenceUnresolvable {\n      reference\n    }\n  }\n}\n\nfragment GoalConfirm_goal on Goal {\n  id\n  phase {\n    kind\n  }\n  verification {\n    __typename\n    ... on GoalVerificationLedgerError {\n      detail\n    }\n    ... on GoalVerificationRecord {\n      completion {\n        __typename\n        ... on GoalProofProven {\n          verdict {\n            ...GoalConfirmProof_verdict\n          }\n        }\n        ... on GoalHumanConfirmed {\n          verdict {\n            ...GoalConfirmProof_verdict\n          }\n        }\n      }\n    }\n  }\n}\n\nfragment GoalVerificationRunsProofVerdict_verdict on GoalProofVerdict {\n  verificationRunId\n  verificationRun {\n    __typename\n    ... on GoalVerificationReviewRun {\n      runId\n      ...GoalVerificationRunsRow_run\n    }\n    ... on GoalVerificationReviewRunUnavailable {\n      reason\n    }\n    ... on Node {\n      __isNode: __typename\n      id\n    }\n  }\n}\n\nfragment GoalVerificationRunsProof_goal on Goal {\n  verification {\n    __typename\n    ... on GoalVerificationRecord {\n      completion {\n        __typename\n        ... on GoalProofProven {\n          verdict {\n            ...GoalVerificationRunsProofVerdict_verdict\n          }\n        }\n        ... on GoalProofRefuted {\n          verdict {\n            ...GoalVerificationRunsProofVerdict_verdict\n          }\n        }\n        ... on GoalHumanConfirmed {\n          verdict {\n            ...GoalVerificationRunsProofVerdict_verdict\n          }\n        }\n        ... on GoalStaleCriterion {\n          historicalCompletion {\n            __typename\n            ... on GoalHistoricalProofProven {\n              verdict {\n                ...GoalVerificationRunsProofVerdict_verdict\n              }\n            }\n            ... on GoalProofRefuted {\n              verdict {\n                ...GoalVerificationRunsProofVerdict_verdict\n              }\n            }\n            ... on GoalHistoricalHumanConfirmed {\n              verdict {\n                ...GoalVerificationRunsProofVerdict_verdict\n              }\n            }\n          }\n        }\n      }\n    }\n  }\n}\n\nfragment GoalVerificationRunsRow_run on GoalVerificationReviewRun {\n  runId\n  authorityActor\n  state {\n    __typename\n    ... on GoalVerificationRunRunning {\n      running\n    }\n    ... on GoalVerificationRunCompleted {\n      evaluatorRuntime\n      evaluatedVerdict {\n        decision\n        reason\n      }\n      outcome {\n        __typename\n        ... on GoalVerificationOutcomeReviewed {\n          reviewed\n        }\n        ... on GoalVerificationOutcomeCommitted {\n          committed\n        }\n        ... on GoalVerificationOutcomeDeferred {\n          detail\n        }\n        ... on GoalVerificationOutcomeRaised {\n          detail\n        }\n        ... on GoalVerificationOutcomeSuperseded {\n          detail\n        }\n        ... on GoalVerificationOutcomeReviewCancelled {\n          detail\n        }\n      }\n    }\n  }\n}\n\nfragment GoalsTabCoreGoal_goal on Goal {\n  goalId\n  criterionRevision\n  title\n  measure {\n    __typename\n    ...GoalsTabMeasure_measure\n  }\n  procedure\n  dueDate\n  priority\n  phase {\n    kind\n    resumePhase\n  }\n  lastReviewNote\n  createdAt\n  updatedAt\n  criterionReview {\n    __typename\n    ... on GoalCriterionReviewViable {\n      reason\n    }\n    ... on GoalCriterionReviewNeedsRevision {\n      reason\n    }\n    ... on GoalCriterionReviewUnavailable {\n      detail\n    }\n    ... on GoalCriterionReviewExecutionUnknown {\n      detail\n    }\n    ... on GoalCriterionReviewPending {\n      detail\n    }\n    ... on GoalCriterionReviewDeferred {\n      detail\n    }\n    ... on GoalCriterionReviewUnchecked {\n      unchecked\n    }\n    ... on GoalCriterionReviewDispatching {\n      dispatching\n    }\n    ... on GoalCriterionReviewJudgmentPending {\n      judgmentPending\n    }\n    ... on GoalCriterionReviewSuperseded {\n      superseded\n    }\n  }\n  verification {\n    __typename\n    ... on GoalVerificationLedgerError {\n      detail\n    }\n    ... on GoalVerificationRecord {\n      completion {\n        __typename\n        ... on GoalCompletionIdle {\n          idle\n        }\n        ... on GoalProofPending {\n          requestId\n          requestedAt\n          criterion {\n            ...GoalsTabCriterion_criterion\n          }\n        }\n        ... on GoalProofProven {\n          verdict {\n            ...GoalsTabProofVerdict_verdict\n          }\n          timing {\n            __typename\n            ... on GoalConfirmationAwaitingTiming {\n              creationToProofSeconds\n              provenAt\n            }\n            ... on GoalConfirmationCompletedTiming {\n              creationToProofSeconds\n              proofToConfirmationSeconds\n            }\n          }\n        }\n        ... on GoalProofRefuted {\n          reason\n          verdict {\n            ...GoalsTabProofVerdict_verdict\n          }\n        }\n        ... on GoalHumanConfirmed {\n          operatorId\n          confirmedAt\n          verdict {\n            ...GoalsTabProofVerdict_verdict\n          }\n          timing {\n            __typename\n            ... on GoalConfirmationAwaitingTiming {\n              creationToProofSeconds\n              provenAt\n            }\n            ... on GoalConfirmationCompletedTiming {\n              creationToProofSeconds\n              proofToConfirmationSeconds\n            }\n          }\n        }\n        ... on GoalStaleCriterion {\n          historicalCompletion {\n            __typename\n            ... on GoalProofPending {\n              requestId\n              requestedAt\n              criterion {\n                ...GoalsTabCriterion_criterion\n              }\n            }\n            ... on GoalHistoricalProofProven {\n              verdict {\n                ...GoalsTabProofVerdict_verdict\n              }\n            }\n            ... on GoalProofRefuted {\n              reason\n              verdict {\n                ...GoalsTabProofVerdict_verdict\n              }\n            }\n            ... on GoalHistoricalHumanConfirmed {\n              operatorId\n              confirmedAt\n              verdict {\n                ...GoalsTabProofVerdict_verdict\n              }\n            }\n          }\n        }\n      }\n    }\n  }\n}\n\nfragment GoalsTabCriterion_criterion on GoalCriterion {\n  revision\n  title\n  procedure\n  measure {\n    __typename\n    ...GoalsTabMeasure_measure\n  }\n}\n\nfragment GoalsTabMeasure_measure on GoalMeasure {\n  __isGoalMeasure: __typename\n  __typename\n  ... on GoalCountMeasure {\n    noun\n    total\n  }\n  ... on GoalQuantityMeasure {\n    unit\n    direction\n    target\n  }\n  ... on GoalDoneWhenMeasure {\n    condition\n  }\n}\n\nfragment GoalsTabProofVerdict_verdict on GoalProofVerdict {\n  requestId\n  verificationRunId\n  actor\n  evidence {\n    __typename\n    ... on EvidenceArtifact {\n      reference\n    }\n    ... on EvidenceBoardPost {\n      reference\n    }\n    ... on EvidenceNote {\n      reference\n    }\n    ... on EvidenceTask {\n      reference\n    }\n    ... on EvidenceUnresolvable {\n      reference\n    }\n  }\n  recordedAt\n  criterion {\n    ...GoalsTabCriterion_criterion\n  }\n}\n"
  }
};
})();

(node as any).hash = "3c71706bb3b5d43d86b6681254234855";

export default node;
