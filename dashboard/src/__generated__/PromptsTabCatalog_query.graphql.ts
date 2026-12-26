/**
 * @generated SignedSource<<b75fcccb4937f3f129d3cbd931a1a15d>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type PromptOperatorSurface = "FRAGMENT" | "PRIMARY" | "%future added value";
export type PromptSource = "FILE" | "MISSING" | "OVERRIDE" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PromptsTabCatalog_query$data = {
  readonly prompts: {
    readonly prompts: ReadonlyArray<{
      readonly authoringIssues: ReadonlyArray<{
        readonly value: string;
      }>;
      readonly category: string;
      readonly description: string;
      readonly key: string;
      readonly operatorSurface: PromptOperatorSurface;
      readonly override: {
        readonly defaultMoved: boolean;
      } | null | undefined;
      readonly source: PromptSource;
      readonly " $fragmentSpreads": FragmentRefs<"PromptDetail_prompt">;
    }>;
    readonly " $fragmentSpreads": FragmentRefs<"PresetDetailOverrides_catalog" | "PromptsHeldBack_catalog">;
  };
  readonly " $fragmentType": "PromptsTabCatalog_query";
};
export type PromptsTabCatalog_query$key = {
  readonly " $data"?: PromptsTabCatalog_query$data;
  readonly " $fragmentSpreads": FragmentRefs<"PromptsTabCatalog_query">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "PromptsTabCatalog_query",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": "PromptCatalog",
      "kind": "LinkedField",
      "name": "prompts",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "concreteType": "PromptItem",
          "kind": "LinkedField",
          "name": "prompts",
          "plural": true,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "key",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "category",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "description",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "operatorSurface",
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
              "concreteType": "PromptAuthoringIssue",
              "kind": "LinkedField",
              "name": "authoringIssues",
              "plural": true,
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "value",
                  "storageKey": null
                }
              ],
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "concreteType": "PromptOverride",
              "kind": "LinkedField",
              "name": "override",
              "plural": false,
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "defaultMoved",
                  "storageKey": null
                }
              ],
              "storageKey": null
            },
            {
              "args": null,
              "kind": "FragmentSpread",
              "name": "PromptDetail_prompt"
            }
          ],
          "storageKey": null
        },
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "PromptsHeldBack_catalog"
        },
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "PresetDetailOverrides_catalog"
        }
      ],
      "storageKey": null
    }
  ],
  "type": "Query",
  "abstractKey": null
};

(node as any).hash = "bb02ada393e8509701a13d31e4cb87f1";

export default node;
