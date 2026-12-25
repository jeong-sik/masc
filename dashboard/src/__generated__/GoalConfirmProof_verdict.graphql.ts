/**
 * @generated SignedSource<<6921a6cf9da2fd386753a864c3ccfb36>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type GoalConfirmProof_verdict$data = {
  readonly actor: string;
  readonly criterion: {
    readonly revision: string;
  };
  readonly evidence: {
    readonly __typename: "EvidenceArtifact";
    readonly reference: string;
  } | {
    readonly __typename: "EvidenceBoardPost";
    readonly reference: string;
  } | {
    readonly __typename: "EvidenceNote";
    readonly reference: string;
  } | {
    readonly __typename: "EvidenceTask";
    readonly reference: string;
  } | {
    readonly __typename: "EvidenceUnresolvable";
    readonly reference: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly recordedAt: string;
  readonly requestId: string;
  readonly verificationRunId: string;
  readonly " $fragmentType": "GoalConfirmProof_verdict";
};
export type GoalConfirmProof_verdict$key = {
  readonly " $data"?: GoalConfirmProof_verdict$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalConfirmProof_verdict">;
};

const node: ReaderFragment = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reference",
    "storageKey": null
  }
];
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "GoalConfirmProof_verdict",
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
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "__typename",
          "storageKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v0/*:: as any*/),
          "type": "EvidenceArtifact",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v0/*:: as any*/),
          "type": "EvidenceBoardPost",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v0/*:: as any*/),
          "type": "EvidenceNote",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v0/*:: as any*/),
          "type": "EvidenceTask",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v0/*:: as any*/),
          "type": "EvidenceUnresolvable",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "GoalProofVerdict",
  "abstractKey": null
};
})();

(node as any).hash = "90519259b2e8b9de1d953cfa8b6df2fa";

export default node;
