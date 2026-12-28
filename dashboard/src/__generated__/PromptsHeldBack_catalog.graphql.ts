/**
 * @generated SignedSource<<8a3b22acf5df4d8c72f961fc5aa19c8a>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type PromptsHeldBack_catalog$data = {
  readonly heldBack: ReadonlyArray<{
    readonly heldBackReason: string | null | undefined;
    readonly id: string;
    readonly " $fragmentSpreads": FragmentRefs<"PromptsHeldBackText_override">;
  } | null | undefined>;
  readonly " $fragmentType": "PromptsHeldBack_catalog";
};
export type PromptsHeldBack_catalog$key = {
  readonly " $data"?: PromptsHeldBack_catalog$data;
  readonly " $fragmentSpreads": FragmentRefs<"PromptsHeldBack_catalog">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "PromptsHeldBack_catalog",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": "PromptOverride",
      "kind": "LinkedField",
      "name": "heldBack",
      "plural": true,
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
          "name": "heldBackReason",
          "storageKey": null
        },
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "PromptsHeldBackText_override"
        }
      ],
      "storageKey": null
    }
  ],
  "type": "PromptCatalog",
  "abstractKey": null
};

(node as any).hash = "8f2212bfdfec0fd3a3784de2121e8c57";

export default node;
