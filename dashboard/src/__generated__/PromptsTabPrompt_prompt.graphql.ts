/**
 * @generated SignedSource<<715fb3b2fa23e8403491875972aec912>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type PromptOperatorSurface = "FRAGMENT" | "PRIMARY" | "%future added value";
export type PromptSource = "FILE" | "MISSING" | "OVERRIDE" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PromptsTabPrompt_prompt$data = {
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
  readonly " $fragmentType": "PromptsTabPrompt_prompt";
};
export type PromptsTabPrompt_prompt$key = {
  readonly " $data"?: PromptsTabPrompt_prompt$data;
  readonly " $fragmentSpreads": FragmentRefs<"PromptsTabPrompt_prompt">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "PromptsTabPrompt_prompt",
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
    }
  ],
  "type": "PromptItem",
  "abstractKey": null
};

(node as any).hash = "a2bed93227a4e85eb5bbc216edaf548d";

export default node;
