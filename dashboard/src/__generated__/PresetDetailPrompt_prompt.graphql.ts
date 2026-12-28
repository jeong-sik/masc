/**
 * @generated SignedSource<<870c14c80c64ba9fc29d9fb2f4f46bc6>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type PromptSource = "FILE" | "MISSING" | "OVERRIDE" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PresetDetailPrompt_prompt$data = {
  readonly effective: string;
  readonly key: string;
  readonly source: PromptSource;
  readonly " $fragmentType": "PresetDetailPrompt_prompt";
};
export type PresetDetailPrompt_prompt$key = {
  readonly " $data"?: PresetDetailPrompt_prompt$data;
  readonly " $fragmentSpreads": FragmentRefs<"PresetDetailPrompt_prompt">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "PresetDetailPrompt_prompt",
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
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "effective",
      "storageKey": null
    }
  ],
  "type": "PromptItem",
  "abstractKey": null
};

(node as any).hash = "2be6f7dbbbde349b4a7861de873d3936";

export default node;
