/**
 * @generated SignedSource<<d720da590186d9a5bc9276d0c5f86cae>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardEntryWrite_result$data = {
  readonly __typename: "BoardEntryWritten";
  readonly __typename: "BoardEntryWritten";
  readonly " $fragmentType": "BoardEntryWrite_result";
} | {
  readonly __typename: "BoardWriteFailed";
  readonly detail: string;
  readonly " $fragmentType": "BoardEntryWrite_result";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "BoardEntryWrite_result";
};
export type BoardEntryWrite_result$key = {
  readonly " $data"?: BoardEntryWrite_result$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardEntryWrite_result">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "BoardEntryWrite_result"
};

(node as any).hash = "3184b2b83c5c93d7454608fdca0ae94c";

export default node;
