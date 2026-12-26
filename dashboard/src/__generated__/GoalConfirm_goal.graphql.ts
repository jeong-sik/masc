/**
 * @generated SignedSource<<467bd186bd20009f6941eaf518211a9b>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type GoalPhaseKind = "AWAITING_CONFIRMATION" | "BLOCKED" | "COMPLETED" | "DROPPED" | "EXECUTING" | "PAUSED" | "VERIFYING" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type GoalConfirm_goal$data = {
  readonly id: string;
  readonly phase: {
    readonly kind: GoalPhaseKind;
  };
  readonly verification: {
    readonly __typename: "GoalVerificationLedgerError";
    readonly detail: string;
  } | {
    readonly __typename: "GoalVerificationRecord";
    readonly completion: {
      readonly __typename: "GoalHumanConfirmed";
      readonly verdict: {
        readonly " $fragmentSpreads": FragmentRefs<"GoalConfirmProof_verdict">;
      };
    } | {
      readonly __typename: "GoalProofProven";
      readonly verdict: {
        readonly " $fragmentSpreads": FragmentRefs<"GoalConfirmProof_verdict">;
      };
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
  readonly " $fragmentType": "GoalConfirm_goal";
};
export type GoalConfirm_goal$key = {
  readonly " $data"?: GoalConfirm_goal$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalConfirm_goal">;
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
        "args": null,
        "kind": "FragmentSpread",
        "name": "GoalConfirmProof_verdict"
      }
    ],
    "storageKey": null
  }
];
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "GoalConfirm_goal",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "id",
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
              "kind": "ScalarField",
              "name": "detail",
              "storageKey": null
            }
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
                  "selections": (v1/*:: as any*/),
                  "type": "GoalProofProven",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v1/*:: as any*/),
                  "type": "GoalHumanConfirmed",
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

(node as any).hash = "325ad878878fe49b2bb8367c158cc2ae";

export default node;
