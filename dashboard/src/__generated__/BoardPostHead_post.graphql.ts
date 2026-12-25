/**
 * @generated SignedSource<<629eb21f46e7ce5678c4d66a20646d90>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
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

(node as any).hash = "c62f0a0d5d8feb591563854bbe15dadb";

export default node;
