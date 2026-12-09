/**
 * @generated SignedSource<<5f2a078036d1dadaff3c2ffb49dc8bcf>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type GoalEvidenceMeasurement_goal$data = {
  readonly measurement: {
    readonly __typename: "GoalMeasurementNotRecorded";
    readonly criterionRevision: string;
  } | {
    readonly __typename: "GoalMeasurementReported";
    readonly actor: string;
    readonly criterionRevision: string;
    readonly evidence: {
      readonly " $fragmentSpreads": FragmentRefs<"GoalEvidenceReference_evidence">;
    };
    readonly observedValue: string;
    readonly recordedAt: string;
  } | {
    readonly __typename: "GoalMeasurementUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly " $fragmentType": "GoalEvidenceMeasurement_goal";
};
export type GoalEvidenceMeasurement_goal$key = {
  readonly " $data"?: GoalEvidenceMeasurement_goal$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalEvidenceMeasurement_goal">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "criterionRevision",
  "storageKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "GoalEvidenceMeasurement_goal",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "measurement",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "__typename",
          "storageKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            (v0/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "observedValue",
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
                {
                  "args": null,
                  "kind": "FragmentSpread",
                  "name": "GoalEvidenceReference_evidence"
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
            (v0/*:: as any*/)
          ],
          "type": "GoalMeasurementNotRecorded",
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
          "type": "GoalMeasurementUnavailable",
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

(node as any).hash = "661c6e0124c490793df9dc53e6cb3336";

export default node;
