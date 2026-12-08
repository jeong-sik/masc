/**
 * @generated SignedSource<<604632e2722043e51b0c0f228c69f9da>>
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
  readonly __typename: "EvidenceFusionRun";
  readonly reference: string;
  readonly runId: string;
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
  readonly __typename: "EvidenceUnresolvable";
  readonly reference: string;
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
          "name": "runId",
          "storageKey": null
        }
      ],
      "type": "EvidenceFusionRun",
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
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v0/*:: as any*/)
      ],
      "type": "EvidenceUnresolvable",
      "abstractKey": null
    }
  ],
  "type": "EvidenceReference",
  "abstractKey": "__isEvidenceReference"
};
})();

(node as any).hash = "6e697d01f7f3a6a800bb1fdcf1155b79";

export default node;
