/**
 * @generated SignedSource<<9ef68869d5469d06964e679d6d6a1ecc>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardPostChain_post$data = {
  readonly predecessors: ReadonlyArray<{
    readonly closed: {
      readonly summary: string | null | undefined;
    } | null | undefined;
    readonly postId: string;
    readonly title: string;
    readonly " $fragmentSpreads": FragmentRefs<"BoardPostHead_post">;
  }>;
  readonly successor: {
    readonly postId: string;
    readonly title: string;
    readonly " $fragmentSpreads": FragmentRefs<"BoardPostHead_post">;
  } | null | undefined;
  readonly " $fragmentType": "BoardPostChain_post";
};
export type BoardPostChain_post$key = {
  readonly " $data"?: BoardPostChain_post$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardPostChain_post">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postId",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v2 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "BoardPostHead_post"
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "BoardPostChain_post",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": "BoardPost",
      "kind": "LinkedField",
      "name": "predecessors",
      "plural": true,
      "selections": [
        (v0/*:: as any*/),
        (v1/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "concreteType": "BoardPostCloseState",
          "kind": "LinkedField",
          "name": "closed",
          "plural": false,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "summary",
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        (v2/*:: as any*/)
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "BoardPost",
      "kind": "LinkedField",
      "name": "successor",
      "plural": false,
      "selections": [
        (v0/*:: as any*/),
        (v1/*:: as any*/),
        (v2/*:: as any*/)
      ],
      "storageKey": null
    }
  ],
  "type": "BoardPost",
  "abstractKey": null
};
})();

(node as any).hash = "2a5408aa2cd1a93eee737a091e62180a";

export default node;
