/**
 * @generated SignedSource<<05f5f0fe76593d77aef8fc8ea4ea0af4>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type WikiSearchResults_search$data = {
  readonly limit: number;
  readonly query: string;
  readonly results: ReadonlyArray<{
    readonly " $fragmentSpreads": FragmentRefs<"WikiSearchResult_hit">;
  }>;
  readonly " $fragmentType": "WikiSearchResults_search";
};
export type WikiSearchResults_search$key = {
  readonly " $data"?: WikiSearchResults_search$data;
  readonly " $fragmentSpreads": FragmentRefs<"WikiSearchResults_search">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "WikiSearchResults_search",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "query",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "limit",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "WikiSearchHit",
      "kind": "LinkedField",
      "name": "results",
      "plural": true,
      "selections": [
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "WikiSearchResult_hit"
        }
      ],
      "storageKey": null
    }
  ],
  "type": "WikiSearch",
  "abstractKey": null
};

(node as any).hash = "0987f3dfd363ea020ed5548ae5c3e2ab";

export default node;
