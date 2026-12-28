/**
 * @generated SignedSource<<1c311443ad2026b89f3b9cf4ca60ab88>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type WikiSource = "DIRECT_EXPERIENCE" | "EXPERIMENT" | "OBSERVATION" | "RESEARCH" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type WikiUnsavedDrafts_page$data = {
  readonly detail: {
    readonly bodyMarkdown: string;
  };
  readonly revision: number;
  readonly sha256: string;
  readonly slug: string;
  readonly source: WikiSource;
  readonly summary: string;
  readonly tags: ReadonlyArray<string>;
  readonly title: string;
  readonly " $fragmentType": "WikiUnsavedDrafts_page";
};
export type WikiUnsavedDrafts_page$key = {
  readonly " $data"?: WikiUnsavedDrafts_page$data;
  readonly " $fragmentSpreads": FragmentRefs<"WikiUnsavedDrafts_page">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "WikiUnsavedDrafts_page"
};

(node as any).hash = "1d7d8ec711ff4f326605479f66400da2";

export default node;
