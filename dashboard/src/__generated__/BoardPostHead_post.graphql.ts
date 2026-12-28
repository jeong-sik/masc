/**
 * @generated SignedSource<<d7f20f54b115ee4796c2f20c779b7c8f>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type BoardVisibility = "DIRECT" | "INTERNAL" | "PUBLIC" | "UNLISTED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type BoardPostHead_post$data = {
  readonly audience: {
    readonly " $fragmentSpreads": FragmentRefs<"BoardAudience_audience">;
  } | null | undefined;
  readonly author: string;
  readonly createdAtIso: string;
  readonly hearth: string | null | undefined;
  readonly origin: {
    readonly turnRef: string | null | undefined;
  } | null | undefined;
  readonly pinned: boolean;
  readonly title: string;
  readonly updatedAtIso: string;
  readonly visibility: BoardVisibility;
  readonly " $fragmentType": "BoardPostHead_post";
};
export type BoardPostHead_post$key = {
  readonly " $data"?: BoardPostHead_post$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardPostHead_post">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "BoardPostHead_post",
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
      "name": "createdAtIso",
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
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "BoardPostOrigin",
      "kind": "LinkedField",
      "name": "origin",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "turnRef",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "BoardPost",
  "abstractKey": null
};

(node as any).hash = "b951709ba7bc3d0a9dfc7f9cd083203a";

export default node;
