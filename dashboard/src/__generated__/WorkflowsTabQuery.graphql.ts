/**
 * @generated SignedSource<<b27d7bc5567271a8731294328ce5a946>>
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
export type WorkflowsTabQuery$variables = Record<PropertyKey, never>;
export type WorkflowsTabQuery$data = {
  readonly mcpClients: {
    readonly clients: ReadonlyArray<{
      readonly " $fragmentSpreads": FragmentRefs<"WorkflowsTabMcpClient_client">;
    }>;
    readonly readFailures: ReadonlyArray<string>;
  };
  readonly planning: {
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
    readonly __typename: "PlanningSnapshot";
    readonly goals: ReadonlyArray<{
      readonly " $fragmentSpreads": FragmentRefs<"GoalsTabCoreGoal_goal">;
    }>;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type WorkflowsTabQuery = {
  response: WorkflowsTabQuery$data;
  variables: WorkflowsTabQuery$variables;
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
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "requestId",
  "storageKey": null
},
v16 = {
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
v17 = {
  "kind": "InlineFragment",
  "selections": [
    (v15/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "requestedAt",
      "storageKey": null
    },
    (v16/*:: as any*/)
  ],
  "type": "GoalProofPending",
  "abstractKey": null
},
v18 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reference",
    "storageKey": null
  }
],
v19 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalProofVerdict",
  "kind": "LinkedField",
  "name": "verdict",
  "plural": false,
  "selections": [
    (v15/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "verificationRunId",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "actor",
      "storageKey": null
    },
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
          "kind": "InlineFragment",
          "selections": (v18/*:: as any*/),
          "type": "EvidenceArtifact",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v18/*:: as any*/),
          "type": "EvidenceBoardPost",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v18/*:: as any*/),
          "type": "EvidenceFusionRun",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v18/*:: as any*/),
          "type": "EvidenceNote",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v18/*:: as any*/),
          "type": "EvidenceTask",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v18/*:: as any*/),
          "type": "EvidenceUnresolvable",
          "abstractKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "recordedAt",
      "storageKey": null
    },
    (v16/*:: as any*/)
  ],
  "storageKey": null
},
v20 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "creationToProofSeconds",
  "storageKey": null
},
v21 = {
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
        (v20/*:: as any*/),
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
        (v20/*:: as any*/),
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
v22 = {
  "kind": "InlineFragment",
  "selections": [
    (v12/*:: as any*/),
    (v19/*:: as any*/)
  ],
  "type": "GoalProofRefuted",
  "abstractKey": null
},
v23 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "operatorId",
  "storageKey": null
},
v24 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "confirmedAt",
  "storageKey": null
},
v25 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "verification",
  "plural": false,
  "selections": [
    (v0/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        (v13/*:: as any*/)
      ],
      "type": "GoalVerificationLedgerError",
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
          "name": "completion",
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
                  "name": "idle",
                  "storageKey": null
                }
              ],
              "type": "GoalCompletionIdle",
              "abstractKey": null
            },
            (v17/*:: as any*/),
            {
              "kind": "InlineFragment",
              "selections": [
                (v19/*:: as any*/),
                (v21/*:: as any*/)
              ],
              "type": "GoalProofProven",
              "abstractKey": null
            },
            (v22/*:: as any*/),
            {
              "kind": "InlineFragment",
              "selections": [
                (v23/*:: as any*/),
                (v24/*:: as any*/),
                (v19/*:: as any*/),
                (v21/*:: as any*/)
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
                    (v17/*:: as any*/),
                    {
                      "kind": "InlineFragment",
                      "selections": [
                        (v19/*:: as any*/)
                      ],
                      "type": "GoalHistoricalProofProven",
                      "abstractKey": null
                    },
                    (v22/*:: as any*/),
                    {
                      "kind": "InlineFragment",
                      "selections": [
                        (v23/*:: as any*/),
                        (v24/*:: as any*/),
                        (v19/*:: as any*/)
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
v26 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v27 = {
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
        (v26/*:: as any*/),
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
v28 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "readFailures",
  "storageKey": null
},
v29 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v30 = [
  (v29/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "name",
    "storageKey": null
  },
  (v26/*:: as any*/)
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "WorkflowsTabQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "planning",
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
                  {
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
                      (v25/*:: as any*/)
                    ],
                    "args": null,
                    "argumentDefinitions": []
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "PlanningSnapshot",
            "abstractKey": null
          },
          (v27/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "McpClientsSnapshot",
        "kind": "LinkedField",
        "name": "mcpClients",
        "plural": false,
        "selections": [
          (v28/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "McpClient",
            "kind": "LinkedField",
            "name": "clients",
            "plural": true,
            "selections": [
              {
                "kind": "InlineDataFragmentSpread",
                "name": "WorkflowsTabMcpClient_client",
                "selections": (v30/*:: as any*/),
                "args": null,
                "argumentDefinitions": []
              }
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
    "name": "WorkflowsTabQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "planning",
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
                  (v25/*:: as any*/),
                  (v29/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "PlanningSnapshot",
            "abstractKey": null
          },
          (v27/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "McpClientsSnapshot",
        "kind": "LinkedField",
        "name": "mcpClients",
        "plural": false,
        "selections": [
          (v28/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "McpClient",
            "kind": "LinkedField",
            "name": "clients",
            "plural": true,
            "selections": (v30/*:: as any*/),
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "cdc6163fc1dd070aa47b76a6e587a193",
    "id": null,
    "metadata": {},
    "name": "WorkflowsTabQuery",
    "operationKind": "query",
    "text": "query WorkflowsTabQuery {\n  planning {\n    __typename\n    ... on PlanningSnapshot {\n      goals {\n        ...GoalsTabCoreGoal_goal\n        id\n      }\n    }\n    ... on GoalStoreUnavailable {\n      reason\n      field\n      file\n      mirror {\n        status\n        goalCount\n      }\n      resetStep\n    }\n  }\n  mcpClients {\n    readFailures\n    clients {\n      ...WorkflowsTabMcpClient_client\n      id\n    }\n  }\n}\n\nfragment GoalsTabCoreGoal_goal on Goal {\n  goalId\n  criterionRevision\n  title\n  measure {\n    __typename\n    ... on GoalCountMeasure {\n      noun\n      total\n    }\n    ... on GoalQuantityMeasure {\n      unit\n      direction\n      target\n    }\n    ... on GoalDoneWhenMeasure {\n      condition\n    }\n  }\n  procedure\n  dueDate\n  priority\n  phase {\n    kind\n    resumePhase\n  }\n  lastReviewNote\n  createdAt\n  updatedAt\n  criterionReview {\n    state\n    reason\n    detail\n  }\n  verification {\n    __typename\n    ... on GoalVerificationLedgerError {\n      detail\n    }\n    ... on GoalVerificationRecord {\n      completion {\n        __typename\n        ... on GoalCompletionIdle {\n          idle\n        }\n        ... on GoalProofPending {\n          requestId\n          requestedAt\n          criterion {\n            revision\n            title\n            procedure\n            measure {\n              __typename\n              ... on GoalCountMeasure {\n                noun\n                total\n              }\n              ... on GoalQuantityMeasure {\n                unit\n                direction\n                target\n              }\n              ... on GoalDoneWhenMeasure {\n                condition\n              }\n            }\n          }\n        }\n        ... on GoalProofProven {\n          verdict {\n            requestId\n            verificationRunId\n            actor\n            evidence {\n              __typename\n              ... on EvidenceArtifact {\n                reference\n              }\n              ... on EvidenceBoardPost {\n                reference\n              }\n              ... on EvidenceFusionRun {\n                reference\n              }\n              ... on EvidenceNote {\n                reference\n              }\n              ... on EvidenceTask {\n                reference\n              }\n              ... on EvidenceUnresolvable {\n                reference\n              }\n            }\n            recordedAt\n            criterion {\n              revision\n              title\n              procedure\n              measure {\n                __typename\n                ... on GoalCountMeasure {\n                  noun\n                  total\n                }\n                ... on GoalQuantityMeasure {\n                  unit\n                  direction\n                  target\n                }\n                ... on GoalDoneWhenMeasure {\n                  condition\n                }\n              }\n            }\n          }\n          timing {\n            __typename\n            ... on GoalConfirmationAwaitingTiming {\n              creationToProofSeconds\n              provenAt\n            }\n            ... on GoalConfirmationCompletedTiming {\n              creationToProofSeconds\n              proofToConfirmationSeconds\n            }\n          }\n        }\n        ... on GoalProofRefuted {\n          reason\n          verdict {\n            requestId\n            verificationRunId\n            actor\n            evidence {\n              __typename\n              ... on EvidenceArtifact {\n                reference\n              }\n              ... on EvidenceBoardPost {\n                reference\n              }\n              ... on EvidenceFusionRun {\n                reference\n              }\n              ... on EvidenceNote {\n                reference\n              }\n              ... on EvidenceTask {\n                reference\n              }\n              ... on EvidenceUnresolvable {\n                reference\n              }\n            }\n            recordedAt\n            criterion {\n              revision\n              title\n              procedure\n              measure {\n                __typename\n                ... on GoalCountMeasure {\n                  noun\n                  total\n                }\n                ... on GoalQuantityMeasure {\n                  unit\n                  direction\n                  target\n                }\n                ... on GoalDoneWhenMeasure {\n                  condition\n                }\n              }\n            }\n          }\n        }\n        ... on GoalHumanConfirmed {\n          operatorId\n          confirmedAt\n          verdict {\n            requestId\n            verificationRunId\n            actor\n            evidence {\n              __typename\n              ... on EvidenceArtifact {\n                reference\n              }\n              ... on EvidenceBoardPost {\n                reference\n              }\n              ... on EvidenceFusionRun {\n                reference\n              }\n              ... on EvidenceNote {\n                reference\n              }\n              ... on EvidenceTask {\n                reference\n              }\n              ... on EvidenceUnresolvable {\n                reference\n              }\n            }\n            recordedAt\n            criterion {\n              revision\n              title\n              procedure\n              measure {\n                __typename\n                ... on GoalCountMeasure {\n                  noun\n                  total\n                }\n                ... on GoalQuantityMeasure {\n                  unit\n                  direction\n                  target\n                }\n                ... on GoalDoneWhenMeasure {\n                  condition\n                }\n              }\n            }\n          }\n          timing {\n            __typename\n            ... on GoalConfirmationAwaitingTiming {\n              creationToProofSeconds\n              provenAt\n            }\n            ... on GoalConfirmationCompletedTiming {\n              creationToProofSeconds\n              proofToConfirmationSeconds\n            }\n          }\n        }\n        ... on GoalStaleCriterion {\n          historicalCompletion {\n            __typename\n            ... on GoalProofPending {\n              requestId\n              requestedAt\n              criterion {\n                revision\n                title\n                procedure\n                measure {\n                  __typename\n                  ... on GoalCountMeasure {\n                    noun\n                    total\n                  }\n                  ... on GoalQuantityMeasure {\n                    unit\n                    direction\n                    target\n                  }\n                  ... on GoalDoneWhenMeasure {\n                    condition\n                  }\n                }\n              }\n            }\n            ... on GoalHistoricalProofProven {\n              verdict {\n                requestId\n                verificationRunId\n                actor\n                evidence {\n                  __typename\n                  ... on EvidenceArtifact {\n                    reference\n                  }\n                  ... on EvidenceBoardPost {\n                    reference\n                  }\n                  ... on EvidenceFusionRun {\n                    reference\n                  }\n                  ... on EvidenceNote {\n                    reference\n                  }\n                  ... on EvidenceTask {\n                    reference\n                  }\n                  ... on EvidenceUnresolvable {\n                    reference\n                  }\n                }\n                recordedAt\n                criterion {\n                  revision\n                  title\n                  procedure\n                  measure {\n                    __typename\n                    ... on GoalCountMeasure {\n                      noun\n                      total\n                    }\n                    ... on GoalQuantityMeasure {\n                      unit\n                      direction\n                      target\n                    }\n                    ... on GoalDoneWhenMeasure {\n                      condition\n                    }\n                  }\n                }\n              }\n            }\n            ... on GoalProofRefuted {\n              reason\n              verdict {\n                requestId\n                verificationRunId\n                actor\n                evidence {\n                  __typename\n                  ... on EvidenceArtifact {\n                    reference\n                  }\n                  ... on EvidenceBoardPost {\n                    reference\n                  }\n                  ... on EvidenceFusionRun {\n                    reference\n                  }\n                  ... on EvidenceNote {\n                    reference\n                  }\n                  ... on EvidenceTask {\n                    reference\n                  }\n                  ... on EvidenceUnresolvable {\n                    reference\n                  }\n                }\n                recordedAt\n                criterion {\n                  revision\n                  title\n                  procedure\n                  measure {\n                    __typename\n                    ... on GoalCountMeasure {\n                      noun\n                      total\n                    }\n                    ... on GoalQuantityMeasure {\n                      unit\n                      direction\n                      target\n                    }\n                    ... on GoalDoneWhenMeasure {\n                      condition\n                    }\n                  }\n                }\n              }\n            }\n            ... on GoalHistoricalHumanConfirmed {\n              operatorId\n              confirmedAt\n              verdict {\n                requestId\n                verificationRunId\n                actor\n                evidence {\n                  __typename\n                  ... on EvidenceArtifact {\n                    reference\n                  }\n                  ... on EvidenceBoardPost {\n                    reference\n                  }\n                  ... on EvidenceFusionRun {\n                    reference\n                  }\n                  ... on EvidenceNote {\n                    reference\n                  }\n                  ... on EvidenceTask {\n                    reference\n                  }\n                  ... on EvidenceUnresolvable {\n                    reference\n                  }\n                }\n                recordedAt\n                criterion {\n                  revision\n                  title\n                  procedure\n                  measure {\n                    __typename\n                    ... on GoalCountMeasure {\n                      noun\n                      total\n                    }\n                    ... on GoalQuantityMeasure {\n                      unit\n                      direction\n                      target\n                    }\n                    ... on GoalDoneWhenMeasure {\n                      condition\n                    }\n                  }\n                }\n              }\n            }\n          }\n        }\n      }\n    }\n  }\n}\n\nfragment WorkflowsTabMcpClient_client on McpClient {\n  id\n  name\n  status\n}\n"
  }
};
})();

(node as any).hash = "fcb63ebd9cc1736caed5c96fcf7e2663";

export default node;
