/**
 * @generated SignedSource<<dd9fd44c487f692a2f04c4fd64b1f156>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type WikiSearchTier = "EVERY_TERM" | "WHOLE_QUERY" | "%future added value";
export type WikiSource = "DIRECT_EXPERIENCE" | "EXPERIMENT" | "OBSERVATION" | "RESEARCH" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type WikiSearchResult_hit$data = {
  readonly matchTier: WikiSearchTier;
  readonly page: {
    readonly id: string;
    readonly revision: number;
    readonly slug: string;
    readonly source: WikiSource;
    readonly summary: string;
    readonly tags: ReadonlyArray<string>;
    readonly title: string;
    readonly updated: string;
  };
  readonly score: number;
  readonly snippets: ReadonlyArray<{
    readonly line: number;
    readonly text: string;
  }>;
  readonly " $fragmentType": "WikiSearchResult_hit";
};
export type WikiSearchResult_hit$key = {
  readonly " $data"?: WikiSearchResult_hit$data;
  readonly " $fragmentSpreads": FragmentRefs<"WikiSearchResult_hit">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "WikiSearchResult_hit",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": "WikiPage",
      "kind": "LinkedField",
      "name": "page",
      "plural": false,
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
          "name": "slug",
          "storageKey": null
        },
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
          "name": "summary",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "source",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "updated",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "revision",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "tags",
          "storageKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "score",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "matchTier",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "WikiSearchSnippet",
      "kind": "LinkedField",
      "name": "snippets",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "line",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "text",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "WikiSearchHit",
  "abstractKey": null
};

(node as any).hash = "2f54c9dd06c7178c0aeadffc64d813c0";

export default node;
