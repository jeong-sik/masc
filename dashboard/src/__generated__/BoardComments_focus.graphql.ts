/**
 * @generated SignedSource<<a7b150d019708f2d32783bca2acdaaec>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardComments_focus$data = {
  readonly ancestors: ReadonlyArray<{
    readonly author: string;
    readonly createdAt: number;
    readonly id: string;
    readonly " $fragmentSpreads": FragmentRefs<"BoardAuthorKarma_entry" | "BoardComment_comment">;
  }>;
  readonly author: string;
  readonly createdAt: number;
  readonly id: string;
  readonly " $fragmentSpreads": FragmentRefs<"BoardAuthorKarma_entry" | "BoardComment_comment">;
  readonly " $fragmentType": "BoardComments_focus";
};
export type BoardComments_focus$key = {
  readonly " $data"?: BoardComments_focus$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardComments_focus">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAt",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "author",
  "storageKey": null
},
v3 = {
  "kind": "InlineDataFragmentSpread",
  "name": "BoardAuthorKarma_entry",
  "selections": [
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "authorKarma",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "unreadableKarmaSources",
          "storageKey": null
        }
      ],
      "type": "BoardEntry",
      "abstractKey": "__isBoardEntry"
    }
  ],
  "args": null,
  "argumentDefinitions": ([]/*:: as any*/)
},
v4 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "BoardComment_comment"
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "BoardComments_focus",
  "selections": [
    (v0/*:: as any*/),
    (v1/*:: as any*/),
    (v2/*:: as any*/),
    (v3/*:: as any*/),
    (v4/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "concreteType": "BoardComment",
      "kind": "LinkedField",
      "name": "ancestors",
      "plural": true,
      "selections": [
        (v0/*:: as any*/),
        (v1/*:: as any*/),
        (v2/*:: as any*/),
        (v3/*:: as any*/),
        (v4/*:: as any*/)
      ],
      "storageKey": null
    }
  ],
  "type": "BoardComment",
  "abstractKey": null
};
})();

(node as any).hash = "4cd6cd1ac0bc07acfa81af62575f9bd7";

export default node;
