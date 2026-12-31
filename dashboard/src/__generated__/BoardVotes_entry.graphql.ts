/**
 * @generated SignedSource<<b58d45850fb5340b6626f19448d54295>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type BoardCurrentVote = "DOWN" | "NONE" | "UP" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type BoardVotes_entry$data = {
  readonly __typename: string;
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
      "name": "__typename",
      "storageKey": null
    },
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

(node as any).hash = "6eca5780043492d26624a9158e6d4930";

export default node;
