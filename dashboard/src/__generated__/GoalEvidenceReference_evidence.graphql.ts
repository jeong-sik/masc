/**
 * @generated SignedSource<<c9731e0a38fda403876696adbb145c11>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type GoalEvidenceReference_evidence$data = {
  readonly __typename: "EvidenceArtifact";
  readonly path: string;
  readonly reference: string;
  readonly " $fragmentType": "GoalEvidenceReference_evidence";
} | {
  readonly __typename: "EvidenceBoardPost";
  readonly postId: string;
  readonly reference: string;
  readonly " $fragmentType": "GoalEvidenceReference_evidence";
} | {
  readonly __typename: "EvidenceNote";
  readonly reference: string;
  readonly text: string;
  readonly " $fragmentType": "GoalEvidenceReference_evidence";
} | {
  readonly __typename: "EvidenceTask";
  readonly reference: string;
  readonly taskId: string;
  readonly " $fragmentType": "GoalEvidenceReference_evidence";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "GoalEvidenceReference_evidence";
};
export type GoalEvidenceReference_evidence$key = {
  readonly " $data"?: GoalEvidenceReference_evidence$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalEvidenceReference_evidence">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reference",
  "storageKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "GoalEvidenceReference_evidence",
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
          "name": "path",
          "storageKey": null
        }
      ],
      "type": "EvidenceArtifact",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v0/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "text",
          "storageKey": null
        }
      ],
      "type": "EvidenceNote",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v0/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "postId",
          "storageKey": null
        }
      ],
      "type": "EvidenceBoardPost",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v0/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "taskId",
          "storageKey": null
        }
      ],
      "type": "EvidenceTask",
      "abstractKey": null
    }
  ],
  "type": "EvidenceReference",
  "abstractKey": "__isEvidenceReference"
};
})();

(node as any).hash = "dcf7fbd1bcdf0c3ccaab75eb3642539e";

export default node;
