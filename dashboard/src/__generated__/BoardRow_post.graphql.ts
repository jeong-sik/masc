/**
 * @generated SignedSource<<fe7c1e30dfa1d6e40be38b71881316ae>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type BoardVisibility = "DIRECT" | "INTERNAL" | "PUBLIC" | "UNLISTED" | "%future added value";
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
  readonly visibility: BoardVisibility;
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
      "name": "visibility",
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

(node as any).hash = "c927d5f9a359b5ba026274f956cfe80a";

export default node;
