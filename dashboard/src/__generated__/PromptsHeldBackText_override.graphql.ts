/**
 * @generated SignedSource<<89b28e7fca26105a87f1311accad3b49>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type PromptsHeldBackText_override$data = {
  readonly heldBackReason: string | null | undefined;
  readonly id: string;
  readonly key: string;
  readonly revision: string;
  readonly value: string;
  readonly " $fragmentType": "PromptsHeldBackText_override";
};
export type PromptsHeldBackText_override$key = {
  readonly " $data"?: PromptsHeldBackText_override$data;
  readonly " $fragmentSpreads": FragmentRefs<"PromptsHeldBackText_override">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "PromptsHeldBackText_override",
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
      "name": "key",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "value",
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
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "revision",
      "storageKey": null
    }
  ],
  "type": "PromptOverride",
  "abstractKey": null
};

(node as any).hash = "f3128057cfb2bd7e95da42059f01eca6";

export default node;
