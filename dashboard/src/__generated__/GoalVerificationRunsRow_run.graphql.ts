/**
 * @generated SignedSource<<9e492f819f64d9235552e4ee0d1ba67f>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type GoalEvaluatedVerdictDecision = "APPROVED" | "REJECTED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type GoalVerificationRunsRow_run$data = {
  readonly authorityActor: string;
  readonly runId: string;
  readonly state: {
    readonly __typename: "GoalVerificationRunCompleted";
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
  } | {
    readonly __typename: "GoalVerificationRunRunning";
    readonly running: boolean;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly " $fragmentType": "GoalVerificationRunsRow_run";
};
export type GoalVerificationRunsRow_run$key = {
  readonly " $data"?: GoalVerificationRunsRow_run$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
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
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
];
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "GoalVerificationRunsRow_run",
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
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "reason",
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
                  "selections": (v1/*:: as any*/),
                  "type": "GoalVerificationOutcomeDeferred",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v1/*:: as any*/),
                  "type": "GoalVerificationOutcomeRaised",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v1/*:: as any*/),
                  "type": "GoalVerificationOutcomeSuperseded",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v1/*:: as any*/),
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
};
})();

(node as any).hash = "9e45919fb6333603deb23dc18fea5368";

export default node;
