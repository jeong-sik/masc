/**
 * @generated SignedSource<<cc776e826cfb848bb5e373708f633b5d>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type HarnessEvaluationGate = "EVALUATOR_UNAVAILABLE" | "INVALID_VERDICT" | "STRUCTURED_TOOL" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type TaskVerificationRunsRow_run$data = {
  readonly authorityActor: string;
  readonly state: {
    readonly __typename: "VerificationRunCompleted";
    readonly evaluatorRuntime: string | null | undefined;
    readonly outcome: {
      readonly __typename: "VerificationOutcomeApproved";
      readonly reason: string;
    } | {
      readonly __typename: "VerificationOutcomeCommitFailed";
      readonly detail: string;
    } | {
      readonly __typename: "VerificationOutcomeExecutionPending";
      readonly detail: string;
    } | {
      readonly __typename: "VerificationOutcomeExecutionRepairRequired";
      readonly detail: string;
    } | {
      readonly __typename: "VerificationOutcomeInfrastructureUnavailable";
      readonly detail: string;
    } | {
      readonly __typename: "VerificationOutcomeNotReviewed";
      readonly detail: string;
      readonly gate: HarnessEvaluationGate;
    } | {
      readonly __typename: "VerificationOutcomeRaised";
      readonly detail: string;
    } | {
      readonly __typename: "VerificationOutcomeRejected";
      readonly reason: string;
    } | {
      readonly __typename: "VerificationOutcomeReviewCancelled";
      readonly detail: string;
    } | {
      readonly __typename: "VerificationOutcomeSuperseded";
      readonly authority: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
  } | {
    readonly __typename: "VerificationRunRunning";
    readonly running: boolean;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly verificationId: string;
  readonly " $fragmentType": "TaskVerificationRunsRow_run";
};
export type TaskVerificationRunsRow_run$key = {
  readonly " $data"?: TaskVerificationRunsRow_run$data;
  readonly " $fragmentSpreads": FragmentRefs<"TaskVerificationRunsRow_run">;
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
    "name": "reason",
    "storageKey": null
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v3 = [
  (v2/*:: as any*/)
];
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "TaskVerificationRunsRow_run",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "verificationId",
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
          "type": "VerificationRunRunning",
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
              "concreteType": null,
              "kind": "LinkedField",
              "name": "outcome",
              "plural": false,
              "selections": [
                (v0/*:: as any*/),
                {
                  "kind": "InlineFragment",
                  "selections": (v1/*:: as any*/),
                  "type": "VerificationOutcomeApproved",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v1/*:: as any*/),
                  "type": "VerificationOutcomeRejected",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v3/*:: as any*/),
                  "type": "VerificationOutcomeInfrastructureUnavailable",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": [
                    {
                      "alias": null,
                      "args": null,
                      "kind": "ScalarField",
                      "name": "gate",
                      "storageKey": null
                    },
                    (v2/*:: as any*/)
                  ],
                  "type": "VerificationOutcomeNotReviewed",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v3/*:: as any*/),
                  "type": "VerificationOutcomeCommitFailed",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v3/*:: as any*/),
                  "type": "VerificationOutcomeExecutionPending",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v3/*:: as any*/),
                  "type": "VerificationOutcomeExecutionRepairRequired",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v3/*:: as any*/),
                  "type": "VerificationOutcomeRaised",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v3/*:: as any*/),
                  "type": "VerificationOutcomeReviewCancelled",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": [
                    {
                      "alias": null,
                      "args": null,
                      "kind": "ScalarField",
                      "name": "authority",
                      "storageKey": null
                    }
                  ],
                  "type": "VerificationOutcomeSuperseded",
                  "abstractKey": null
                }
              ],
              "storageKey": null
            }
          ],
          "type": "VerificationRunCompleted",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "VerificationRun",
  "abstractKey": null
};
})();

(node as any).hash = "743ac1e444e334bfc4c1f5320aec9aee";

export default node;
