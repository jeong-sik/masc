/**
 * @generated SignedSource<<b8f525ab4c6b7d9ae4a931d5dc0e1f2e>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type BoardSource = "COMMENTS" | "POSTS" | "REACTIONS" | "VOTES" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type BoardAuthorKarma_entry$data = {
  readonly authorKarma: number;
  readonly unreadableKarmaSources: ReadonlyArray<BoardSource>;
  readonly " $fragmentType": "BoardAuthorKarma_entry";
};
export type BoardAuthorKarma_entry$key = {
  readonly " $data"?: BoardAuthorKarma_entry$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardAuthorKarma_entry">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "BoardAuthorKarma_entry"
};

(node as any).hash = "cb0c3291f336cf684a5c2b51bded6aa9";

export default node;
