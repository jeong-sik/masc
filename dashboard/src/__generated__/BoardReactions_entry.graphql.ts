/**
 * @generated SignedSource<<2be8a9803c9ec93c907d9df3f58e1b96>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardReactions_entry$data = {
  readonly id: string;
  readonly reactions: ReadonlyArray<{
    readonly count: number;
    readonly emoji: string;
    readonly reacted: boolean;
  }> | null | undefined;
  readonly supportedReactionEmojis: ReadonlyArray<string>;
  readonly " $fragmentType": "BoardReactions_entry";
};
export type BoardReactions_entry$key = {
  readonly " $data"?: BoardReactions_entry$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardReactions_entry">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "BoardReactions_entry",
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
      "concreteType": "BoardReactionSummary",
      "kind": "LinkedField",
      "name": "reactions",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "emoji",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "count",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "reacted",
          "storageKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "supportedReactionEmojis",
      "storageKey": null
    }
  ],
  "type": "BoardEntry",
  "abstractKey": "__isBoardEntry"
};

(node as any).hash = "601cee8b0f3608adeb0f800a9679682c";

export default node;
