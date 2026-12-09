/**
 * @generated SignedSource<<c218f9619a0187d0458d156acee4a349>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type GoalVerificationRunsProof_goal$data = {
  readonly verification: {
    readonly __typename: "GoalVerificationRecord";
    readonly completion: {
      readonly __typename: "GoalHumanConfirmed";
      readonly verdict: {
        readonly verificationRun: {
          readonly runId: string;
          readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
        } | null | undefined;
        readonly verificationRunId: string;
      };
    } | {
      readonly __typename: "GoalProofProven";
      readonly verdict: {
        readonly verificationRun: {
          readonly runId: string;
          readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
        } | null | undefined;
        readonly verificationRunId: string;
      };
    } | {
      readonly __typename: "GoalProofRefuted";
      readonly verdict: {
        readonly verificationRun: {
          readonly runId: string;
          readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
        } | null | undefined;
        readonly verificationRunId: string;
      };
    } | {
      readonly __typename: "GoalStaleCriterion";
      readonly historicalCompletion: {
        readonly __typename: "GoalHumanConfirmed";
        readonly verdict: {
          readonly verificationRun: {
            readonly runId: string;
            readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
          } | null | undefined;
          readonly verificationRunId: string;
        };
      } | {
        readonly __typename: "GoalProofProven";
        readonly verdict: {
          readonly verificationRun: {
            readonly runId: string;
            readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
          } | null | undefined;
          readonly verificationRunId: string;
        };
      } | {
        readonly __typename: "GoalProofRefuted";
        readonly verdict: {
          readonly verificationRun: {
            readonly runId: string;
            readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
          } | null | undefined;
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
        "concreteType": "GoalVerificationReviewRun",
        "kind": "LinkedField",
        "name": "verificationRun",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "runId",
            "storageKey": null
          },
          {
            "args": null,
            "kind": "FragmentSpread",
            "name": "GoalVerificationRunsRow_run"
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
  "type": "GoalProofProven",
  "abstractKey": null
},
v3 = {
  "kind": "InlineFragment",
  "selections": (v1/*:: as any*/),
  "type": "GoalProofRefuted",
  "abstractKey": null
},
v4 = {
  "kind": "InlineFragment",
  "selections": (v1/*:: as any*/),
  "type": "GoalHumanConfirmed",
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
                (v2/*:: as any*/),
                (v3/*:: as any*/),
                (v4/*:: as any*/),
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
                        (v2/*:: as any*/),
                        (v3/*:: as any*/),
                        (v4/*:: as any*/)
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

(node as any).hash = "9a6874d242246db950cc7c2aaaa9a18c";

export default node;
