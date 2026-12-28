/**
 * @generated SignedSource<<66ae56aecc051b60d3d98ae79f0d8e45>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type GoalMirrorStatusKind = "MIRROR_ABSENT" | "MIRROR_DECODES" | "MIRROR_NONREGULAR" | "MIRROR_REJECTED" | "MIRROR_UNREADABLE" | "%future added value";
export type GoalPhaseKind = "AWAITING_CONFIRMATION" | "BLOCKED" | "COMPLETED" | "DROPPED" | "EXECUTING" | "PAUSED" | "VERIFYING" | "%future added value";
export type GoalResetStepKind = "INSPECT_PATH" | "REPAIR_FIELD" | "RESET_GOAL_STORE" | "RESTORE_PERMISSION" | "%future added value";
export type GoalResumablePhase = "AWAITING_CONFIRMATION" | "EXECUTING" | "VERIFYING" | "%future added value";
export type GoalUnavailableReasonKind = "MISSING_AFTER_INIT" | "NONREGULAR" | "NOT_JSON" | "SCHEMA_REJECTED" | "UNREADABLE" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type InboxGoalsAwaiting_query$data = {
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
      readonly goalId: string;
      readonly measure: {
        readonly " $fragmentSpreads": FragmentRefs<"GoalsTabMeasure_measure">;
      };
      readonly phase: {
        readonly kind: GoalPhaseKind;
        readonly resumePhase: GoalResumablePhase | null | undefined;
      };
      readonly procedure: string;
      readonly pushedToOperator: boolean | null | undefined;
      readonly title: string;
      readonly updatedAt: string;
      readonly verification: {
        readonly completion?: {
          readonly timing?: {
            readonly provenAt?: string | null | undefined;
          } | null | undefined;
        };
      };
      readonly " $fragmentSpreads": FragmentRefs<"GoalConfirm_goal">;
    }>;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly " $fragmentType": "InboxGoalsAwaiting_query";
};
export type InboxGoalsAwaiting_query$key = {
  readonly " $data"?: InboxGoalsAwaiting_query$data;
  readonly " $fragmentSpreads": FragmentRefs<"InboxGoalsAwaiting_query">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "InboxGoalsAwaiting_query",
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
              "args": [
                {
                  "kind": "Literal",
                  "name": "phase",
                  "value": "AWAITING_CONFIRMATION"
                }
              ],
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
                  "name": "updatedAt",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "pushedToOperator",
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
                    {
                      "kind": "InlineDataFragmentSpread",
                      "name": "GoalsTabMeasure_measure",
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
                      "args": null,
                      "argumentDefinitions": []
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
                                }
                              ],
                              "type": "GoalProofProven",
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
                {
                  "args": null,
                  "kind": "FragmentSpread",
                  "name": "GoalConfirm_goal"
                }
              ],
              "storageKey": "goals(phase:\"AWAITING_CONFIRMATION\")"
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
  ],
  "type": "Query",
  "abstractKey": null
};
})();

(node as any).hash = "61cef1d561d159135cf9af20cffb9560";

export default node;
