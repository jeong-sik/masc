/**
 * @generated SignedSource<<d06bc793621a75f89d8064b537d46f6b>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type PromptWritesAnswer_prompt$data = {
  readonly override: {
    readonly " $fragmentSpreads": FragmentRefs<"PromptsHeldBackText_override">;
  } | null | undefined;
  readonly " $fragmentSpreads": FragmentRefs<"PresetDetailPrompt_prompt" | "PromptDetail_prompt" | "PromptsTabPrompt_prompt">;
  readonly " $fragmentType": "PromptWritesAnswer_prompt";
};
export type PromptWritesAnswer_prompt$key = {
  readonly " $data"?: PromptWritesAnswer_prompt$data;
  readonly " $fragmentSpreads": FragmentRefs<"PromptWritesAnswer_prompt">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "PromptWritesAnswer_prompt",
  "selections": [
    {
      "args": null,
      "kind": "FragmentSpread",
      "name": "PromptsTabPrompt_prompt"
    },
    {
      "args": null,
      "kind": "FragmentSpread",
      "name": "PromptDetail_prompt"
    },
    {
      "args": null,
      "kind": "FragmentSpread",
      "name": "PresetDetailPrompt_prompt"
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
          "args": null,
          "kind": "FragmentSpread",
          "name": "PromptsHeldBackText_override"
        }
      ],
      "storageKey": null
    }
  ],
  "type": "PromptItem",
  "abstractKey": null
};

(node as any).hash = "c113366bf55195952ae9e6b500f637c8";

export default node;
