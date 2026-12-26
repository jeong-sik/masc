/**
 * @generated SignedSource<<ce4f029a95be79d7cbb41b4e80cb1091>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardComments_focus$data = {
  readonly ancestors: ReadonlyArray<{
    readonly createdAt: number;
    readonly id: string;
    readonly " $fragmentSpreads": FragmentRefs<"BoardComment_comment">;
  }>;
  readonly createdAt: number;
  readonly id: string;
  readonly " $fragmentSpreads": FragmentRefs<"BoardComment_comment">;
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
        (v2/*:: as any*/)
      ],
      "storageKey": null
    }
  ],
  "type": "BoardComment",
  "abstractKey": null
};
})();

(node as any).hash = "1b7633bb4b2d10b63ef245081e04521e";

export default node;
