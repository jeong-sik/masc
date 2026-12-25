/**
 * @generated SignedSource<<9e9ecacbae3a280735daed1d907c30b1>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardComment_comment$data = {
  readonly attachments: ReadonlyArray<{
    readonly " $fragmentSpreads": FragmentRefs<"AttachmentNodes_attachments">;
  }>;
  readonly audience: {
    readonly " $fragmentSpreads": FragmentRefs<"BoardAudience_audience">;
  } | null | undefined;
  readonly author: string;
  readonly commentId: string;
  readonly content: string;
  readonly createdAtIso: string;
  readonly id: string;
  readonly parent: {
    readonly id: string;
  } | null | undefined;
  readonly " $fragmentSpreads": FragmentRefs<"BoardReactions_entry" | "BoardVotes_entry">;
  readonly " $fragmentType": "BoardComment_comment";
};
export type BoardComment_comment$key = {
  readonly " $data"?: BoardComment_comment$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardComment_comment">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "BoardComment_comment",
  "selections": [
    (v0/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "commentId",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "BoardComment",
      "kind": "LinkedField",
      "name": "parent",
      "plural": false,
      "selections": [
        (v0/*:: as any*/)
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "author",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "content",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "createdAtIso",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "audience",
      "plural": false,
      "selections": [
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "BoardAudience_audience"
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "attachments",
      "plural": true,
      "selections": [
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "AttachmentNodes_attachments"
        }
      ],
      "storageKey": null
    },
    {
      "args": null,
      "kind": "FragmentSpread",
      "name": "BoardReactions_entry"
    },
    {
      "args": null,
      "kind": "FragmentSpread",
      "name": "BoardVotes_entry"
    }
  ],
  "type": "BoardComment",
  "abstractKey": null
};
})();

(node as any).hash = "c90cf8ee7698be7fb35ce7c8e11185d9";

export default node;
