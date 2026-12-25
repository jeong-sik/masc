/**
 * @generated SignedSource<<9f2040f08c5f2e849b77837032754686>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type BoardPostMediaKind = "AUDIO" | "EXTERNAL_LINK" | "FILE" | "IMAGE" | "MIDI" | "SCORE" | "VIDEO" | "YOUTUBE" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type BoardTypedMedia_media$data = ReadonlyArray<{
  readonly __typename: "BoardPostMediaArtifact";
  readonly bytes: number;
  readonly kind: BoardPostMediaKind;
  readonly name: string | null | undefined;
  readonly sha256: string;
  readonly " $fragmentType": "BoardTypedMedia_media";
} | {
  readonly __typename: "BoardPostMediaUrl";
  readonly kind: BoardPostMediaKind;
  readonly name: string | null | undefined;
  readonly url: string;
  readonly " $fragmentType": "BoardTypedMedia_media";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "BoardTypedMedia_media";
}>;
export type BoardTypedMedia_media$key = ReadonlyArray<{
  readonly " $data"?: BoardTypedMedia_media$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardTypedMedia_media">;
}>;

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": {
    "plural": true
  },
  "name": "BoardTypedMedia_media",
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
        (v1/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "sha256",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "bytes",
          "storageKey": null
        }
      ],
      "type": "BoardPostMediaArtifact",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v0/*:: as any*/),
        (v1/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "url",
          "storageKey": null
        }
      ],
      "type": "BoardPostMediaUrl",
      "abstractKey": null
    }
  ],
  "type": "BoardPostMedia",
  "abstractKey": "__isBoardPostMedia"
};
})();

(node as any).hash = "8c3bde7b547aaea0ec7a9f9db831efd2";

export default node;
