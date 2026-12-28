/**
 * @generated SignedSource<<202bd2a1a7cdb3c88ab4a7eeb0ef7e7a>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type PromptSource = "FILE" | "MISSING" | "OVERRIDE" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PresetDetailOverrides_catalog$data = {
  readonly prompts: ReadonlyArray<{
    readonly key: string;
    readonly source: PromptSource;
    readonly " $fragmentSpreads": FragmentRefs<"PresetDetailPrompt_prompt">;
  }>;
  readonly " $fragmentType": "PresetDetailOverrides_catalog";
};
export type PresetDetailOverrides_catalog$key = {
  readonly " $data"?: PresetDetailOverrides_catalog$data;
  readonly " $fragmentSpreads": FragmentRefs<"PresetDetailOverrides_catalog">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "PresetDetailOverrides_catalog",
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
          "name": "source",
          "storageKey": null
        },
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "PresetDetailPrompt_prompt"
        }
      ],
      "storageKey": null
    }
  ],
  "type": "PromptCatalog",
  "abstractKey": null
};

(node as any).hash = "818dfd880b870eedb8deda786b6bac61";

export default node;
