/**
 * @generated SignedSource<<703201faaf710a08b539abaa089583b1>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type BoardCurrentVote = "DOWN" | "NONE" | "UP" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type BoardVotes_entry$data = {
  readonly currentVote: BoardCurrentVote | null | undefined;
  readonly id: string;
  readonly votes: number;
  readonly " $fragmentType": "BoardVotes_entry";
};
export type BoardVotes_entry$key = {
  readonly " $data"?: BoardVotes_entry$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardVotes_entry">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "BoardVotes_entry",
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
      "name": "votes",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "currentVote",
      "storageKey": null
    }
  ],
  "type": "BoardEntry",
  "abstractKey": "__isBoardEntry"
};

(node as any).hash = "61455a7c4e07d00bb0cb07802cf7203d";

export default node;
