/**
 * @generated SignedSource<<7a373d5b7cefdcc4dec2cc4e510d9608>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardPostModeration_post$data = {
  readonly id: string;
  readonly pinned: boolean;
  readonly " $fragmentType": "BoardPostModeration_post";
};
export type BoardPostModeration_post$key = {
  readonly " $data"?: BoardPostModeration_post$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardPostModeration_post">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "BoardPostModeration_post",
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
      "kind": "ScalarField",
      "name": "pinned",
      "storageKey": null
    }
  ],
  "type": "BoardPost",
  "abstractKey": null
};

(node as any).hash = "ade27acad50d71727fd64865a142097e";

export default node;
