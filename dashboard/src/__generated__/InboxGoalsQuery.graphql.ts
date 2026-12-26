/**
 * @generated SignedSource<<a60f9fc11dd53926e50b9e5470646f54>>
 * @relayHash d365f7e7c2e12fc3a952a3e4e5748165
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 95d1a13a207e73a018aafc2765ea446b986b07dd385aff1c70b4aa6688ffd768

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type InboxGoalsQuery$variables = Record<PropertyKey, never>;
export type InboxGoalsQuery$data = {
  readonly " $fragmentSpreads": FragmentRefs<"InboxGoalsAwaiting_query">;
};
export type InboxGoalsQuery = {
  response: InboxGoalsQuery$data;
  variables: InboxGoalsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reference",
    "storageKey": null
  }
],
v2 = {
  "alias": null,
  "args": null,
  "concreteType": "GoalProofVerdict",
  "kind": "LinkedField",
  "name": "verdict",
  "plural": false,
  "selections": [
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
      "kind": "ScalarField",
      "name": "verificationRunId",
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
        }
      ],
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
      "kind": "ScalarField",
      "name": "recordedAt",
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
          "selections": (v1/*:: as any*/),
          "type": "EvidenceArtifact",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v1/*:: as any*/),
          "type": "EvidenceBoardPost",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v1/*:: as any*/),
          "type": "EvidenceNote",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v1/*:: as any*/),
          "type": "EvidenceTask",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v1/*:: as any*/),
          "type": "EvidenceUnresolvable",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "InboxGoalsQuery",
    "selections": [
      {
        "args": null,
        "kind": "FragmentSpread",
        "name": "InboxGoalsAwaiting_query"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "InboxGoalsQuery",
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
                        "kind": "TypeDiscriminator",
                        "abstractKey": "__isGoalMeasure"
                      },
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
                  {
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
                  {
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
                                    "concreteType": null,
                                    "kind": "LinkedField",
                                    "name": "timing",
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
                                            "name": "provenAt",
                                            "storageKey": null
                                          }
                                        ],
                                        "type": "GoalConfirmationAwaitingTiming",
                                        "abstractKey": null
                                      }
                                    ],
                                    "storageKey": null
                                  },
                                  (v2/*:: as any*/)
                                ],
                                "type": "GoalProofProven",
                                "abstractKey": null
                              },
                              {
                                "kind": "InlineFragment",
                                "selections": [
                                  (v2/*:: as any*/)
                                ],
                                "type": "GoalHumanConfirmed",
                                "abstractKey": null
                              }
                            ],
                            "storageKey": null
                          }
                        ],
                        "type": "GoalVerificationRecord",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "detail",
                            "storageKey": null
                          }
                        ],
                        "type": "GoalVerificationLedgerError",
                        "abstractKey": null
                      }
                    ],
                    "storageKey": null
                  },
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
            "type": "PlanningSnapshot",
            "abstractKey": null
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
              },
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
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "d365f7e7c2e12fc3a952a3e4e5748165",
    "id": "95d1a13a207e73a018aafc2765ea446b986b07dd385aff1c70b4aa6688ffd768",
    "metadata": {},
    "name": "InboxGoalsQuery",
    "operationKind": "query",
    "text": "query InboxGoalsQuery {\n  ...InboxGoalsAwaiting_query\n}\n\nfragment GoalConfirmProof_verdict on GoalProofVerdict {\n  requestId\n  verificationRunId\n  criterion {\n    revision\n  }\n  actor\n  recordedAt\n  evidence {\n    __typename\n    ... on EvidenceArtifact {\n      reference\n    }\n    ... on EvidenceBoardPost {\n      reference\n    }\n    ... on EvidenceNote {\n      reference\n    }\n    ... on EvidenceTask {\n      reference\n    }\n    ... on EvidenceUnresolvable {\n      reference\n    }\n  }\n}\n\nfragment GoalConfirm_goal on Goal {\n  id\n  phase {\n    kind\n  }\n  verification {\n    __typename\n    ... on GoalVerificationLedgerError {\n      detail\n    }\n    ... on GoalVerificationRecord {\n      completion {\n        __typename\n        ... on GoalProofProven {\n          verdict {\n            ...GoalConfirmProof_verdict\n          }\n        }\n        ... on GoalHumanConfirmed {\n          verdict {\n            ...GoalConfirmProof_verdict\n          }\n        }\n      }\n    }\n  }\n}\n\nfragment GoalsTabMeasure_measure on GoalMeasure {\n  __isGoalMeasure: __typename\n  __typename\n  ... on GoalCountMeasure {\n    noun\n    total\n  }\n  ... on GoalQuantityMeasure {\n    unit\n    direction\n    target\n  }\n  ... on GoalDoneWhenMeasure {\n    condition\n  }\n}\n\nfragment InboxGoalsAwaiting_query on Query {\n  planning {\n    __typename\n    ... on PlanningSnapshot {\n      goals {\n        goalId\n        title\n        procedure\n        measure {\n          __typename\n          ...GoalsTabMeasure_measure\n        }\n        phase {\n          kind\n          resumePhase\n        }\n        verification {\n          __typename\n          ... on GoalVerificationRecord {\n            completion {\n              __typename\n              ... on GoalProofProven {\n                timing {\n                  __typename\n                  ... on GoalConfirmationAwaitingTiming {\n                    provenAt\n                  }\n                }\n              }\n            }\n          }\n        }\n        ...GoalConfirm_goal\n        id\n      }\n    }\n    ... on GoalStoreUnavailable {\n      reason\n      field\n      file\n      mirror {\n        status\n        goalCount\n      }\n      resetStep\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "62b90157074958be001cd5baef800d5a";

export default node;
