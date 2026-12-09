/**
 * @generated SignedSource<<0d5c1e10e83b946ae41870a2cad57ae9>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type VerificationRunUnavailableReason = "ABSENT" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type GoalVerificationRunsProof_goal$data = {
  readonly verification: {
    readonly __typename: "GoalVerificationRecord";
    readonly completion: {
      readonly __typename: "GoalHumanConfirmed";
      readonly verdict: {
        readonly verificationRun: {
          readonly __typename: "GoalVerificationReviewRun";
          readonly GoalVerificationRunsRow_run: {
            readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
          } | null | undefined;
          readonly runId: string;
        } | {
          readonly __typename: "GoalVerificationReviewRunUnavailable";
          readonly reason: VerificationRunUnavailableReason;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly verificationRunId: string;
      };
    } | {
      readonly __typename: "GoalProofProven";
      readonly verdict: {
        readonly verificationRun: {
          readonly __typename: "GoalVerificationReviewRun";
          readonly GoalVerificationRunsRow_run: {
            readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
          } | null | undefined;
          readonly runId: string;
        } | {
          readonly __typename: "GoalVerificationReviewRunUnavailable";
          readonly reason: VerificationRunUnavailableReason;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly verificationRunId: string;
      };
    } | {
      readonly __typename: "GoalProofRefuted";
      readonly verdict: {
        readonly verificationRun: {
          readonly __typename: "GoalVerificationReviewRun";
          readonly GoalVerificationRunsRow_run: {
            readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
          } | null | undefined;
          readonly runId: string;
        } | {
          readonly __typename: "GoalVerificationReviewRunUnavailable";
          readonly reason: VerificationRunUnavailableReason;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly verificationRunId: string;
      };
    } | {
      readonly __typename: "GoalStaleCriterion";
      readonly historicalCompletion: {
        readonly __typename: "GoalHistoricalHumanConfirmed";
        readonly verdict: {
          readonly verificationRun: {
            readonly __typename: "GoalVerificationReviewRun";
            readonly GoalVerificationRunsRow_run: {
              readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
            } | null | undefined;
            readonly runId: string;
          } | {
            readonly __typename: "GoalVerificationReviewRunUnavailable";
            readonly reason: VerificationRunUnavailableReason;
          } | {
            // This will never be '%other', but we need some
            // value in case none of the concrete values match.
            readonly __typename: "%other";
          };
          readonly verificationRunId: string;
        };
      } | {
        readonly __typename: "GoalHistoricalProofProven";
        readonly verdict: {
          readonly verificationRun: {
            readonly __typename: "GoalVerificationReviewRun";
            readonly GoalVerificationRunsRow_run: {
              readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
            } | null | undefined;
            readonly runId: string;
          } | {
            readonly __typename: "GoalVerificationReviewRunUnavailable";
            readonly reason: VerificationRunUnavailableReason;
          } | {
            // This will never be '%other', but we need some
            // value in case none of the concrete values match.
            readonly __typename: "%other";
          };
          readonly verificationRunId: string;
        };
      } | {
        readonly __typename: "GoalProofRefuted";
        readonly verdict: {
          readonly verificationRun: {
            readonly __typename: "GoalVerificationReviewRun";
            readonly GoalVerificationRunsRow_run: {
              readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
            } | null | undefined;
            readonly runId: string;
          } | {
            readonly __typename: "GoalVerificationReviewRunUnavailable";
            readonly reason: VerificationRunUnavailableReason;
          } | {
            // This will never be '%other', but we need some
            // value in case none of the concrete values match.
            readonly __typename: "%other";
          };
          readonly verificationRunId: string;
        };
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      } | null | undefined;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly " $fragmentType": "GoalVerificationRunsProof_goal";
};
export type GoalVerificationRunsProof_goal$key = {
  readonly " $data"?: GoalVerificationRunsProof_goal$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsProof_goal">;
};

const node: ReaderFragment = (function(){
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
    "concreteType": "GoalProofVerdict",
    "kind": "LinkedField",
    "name": "verdict",
    "plural": false,
    "selections": [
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
        "concreteType": null,
        "kind": "LinkedField",
        "name": "verificationRun",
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
                "name": "runId",
                "storageKey": null
              },
              {
                "fragment": {
                  "kind": "InlineFragment",
                  "selections": [
                    {
                      "args": null,
                      "kind": "FragmentSpread",
                      "name": "GoalVerificationRunsRow_run"
                    }
                  ],
                  "type": "GoalVerificationReviewRun",
                  "abstractKey": null
                },
                "kind": "AliasedInlineFragmentSpread",
                "name": "GoalVerificationRunsRow_run"
              }
            ],
            "type": "GoalVerificationReviewRun",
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
              }
            ],
            "type": "GoalVerificationReviewRunUnavailable",
            "abstractKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
],
v2 = {
  "kind": "InlineFragment",
  "selections": (v1/*:: as any*/),
  "type": "GoalProofRefuted",
  "abstractKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "GoalVerificationRunsProof_goal",
  "selections": [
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
                  "selections": (v1/*:: as any*/),
                  "type": "GoalProofProven",
                  "abstractKey": null
                },
                (v2/*:: as any*/),
                {
                  "kind": "InlineFragment",
                  "selections": (v1/*:: as any*/),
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
                        {
                          "kind": "InlineFragment",
                          "selections": (v1/*:: as any*/),
                          "type": "GoalHistoricalProofProven",
                          "abstractKey": null
                        },
                        (v2/*:: as any*/),
                        {
                          "kind": "InlineFragment",
                          "selections": (v1/*:: as any*/),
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
  "type": "Goal",
  "abstractKey": null
};
})();

(node as any).hash = "92f3680f2d0d254eaf48bd9d1b18a1fd";

export default node;
