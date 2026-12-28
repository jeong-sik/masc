/**
 * @generated SignedSource<<69d53289848c4b12dac59f7cd20e5923>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type PromptOperatorSurface = "FRAGMENT" | "PRIMARY" | "%future added value";
export type PromptSource = "FILE" | "MISSING" | "OVERRIDE" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PromptDetail_prompt$data = {
  readonly authoringIssues: ReadonlyArray<{
    readonly field: string;
    readonly sourceFile: string;
    readonly value: string;
  }>;
  readonly description: string;
  readonly effective: string;
  readonly filePath: string | null | undefined;
  readonly fileValue: string | null | undefined;
  readonly id: string;
  readonly key: string;
  readonly operatorSurface: PromptOperatorSurface;
  readonly override: {
    readonly defaultMoved: boolean;
    readonly id: string;
    readonly key: string;
    readonly revision: string;
  } | null | undefined;
  readonly revision: string;
  readonly source: PromptSource;
  readonly templateVariables: ReadonlyArray<string>;
  readonly " $fragmentType": "PromptDetail_prompt";
};
export type PromptDetail_prompt$key = {
  readonly " $data"?: PromptDetail_prompt$data;
  readonly " $fragmentSpreads": FragmentRefs<"PromptDetail_prompt">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "key",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "PromptDetail_prompt",
  "selections": [
    (v0/*:: as any*/),
    (v1/*:: as any*/),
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
      "kind": "ScalarField",
      "name": "effective",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "fileValue",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "filePath",
      "storageKey": null
    },
    (v2/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "templateVariables",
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
          "name": "field",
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
          "name": "sourceFile",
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
        (v0/*:: as any*/),
        (v1/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "defaultMoved",
          "storageKey": null
        },
        (v2/*:: as any*/)
      ],
      "storageKey": null
    }
  ],
  "type": "PromptItem",
  "abstractKey": null
};
})();

(node as any).hash = "dbce7e289a2e2a838f5e63fe821da710";

export default node;
