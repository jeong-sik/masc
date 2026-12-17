/**
 * @generated SignedSource<<ce4d18163a04ff8d161a65011152bf92>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type WikiEmbedCard_page$data = {
  readonly revision: number;
  readonly slug: string;
  readonly summary: string;
  readonly title: string;
  readonly " $fragmentType": "WikiEmbedCard_page";
};
export type WikiEmbedCard_page$key = {
  readonly " $data"?: WikiEmbedCard_page$data;
  readonly " $fragmentSpreads": FragmentRefs<"WikiEmbedCard_page">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "WikiEmbedCard_page"
};

(node as any).hash = "6e5f71da9a2a7aba2e938f9360f8ef12";

export default node;
