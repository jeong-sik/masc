/**
 * @generated SignedSource<<e87e0835523ffc863ef713a0637538ec>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardRow_post$data = {
  readonly attachmentCount: number;
  readonly audience: {
    readonly " $fragmentSpreads": FragmentRefs<"BoardAudience_audience">;
  } | null | undefined;
  readonly author: string;
  readonly hearth: string | null | undefined;
  readonly pinned: boolean;
  readonly predecessorCount: number;
  readonly replyCount: number;
  readonly title: string;
  readonly updatedAtIso: string;
  readonly votes: number;
  readonly " $fragmentType": "BoardRow_post";
};
export type BoardRow_post$key = {
  readonly " $data"?: BoardRow_post$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardRow_post">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "BoardRow_post",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "title",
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
      "name": "hearth",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "pinned",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "votes",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "replyCount",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "attachmentCount",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "predecessorCount",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "updatedAtIso",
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
    }
  ],
  "type": "BoardPost",
  "abstractKey": null
};

(node as any).hash = "68f0f805b6fbcfb53e3a11e5e82af27d";

export default node;
