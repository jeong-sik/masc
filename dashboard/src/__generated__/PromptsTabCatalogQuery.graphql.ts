/**
 * @generated SignedSource<<37ca7840b6d6e08d67a0b153cdc9ae7b>>
 * @relayHash ffddbd838087d416f4f8051ab92143a8
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID a45513492d7e76723671b7f60f9fb853c40b721f2459fa4ff0317e92bfe60fbe

import { ConcreteRequest } from 'relay-runtime';
export type PromptAuthoringIssueCode = "INVALID_OPERATOR_SURFACE" | "%future added value";
export type PromptOperatorSurface = "FRAGMENT" | "PRIMARY" | "%future added value";
export type PromptSource = "FILE" | "MISSING" | "OVERRIDE" | "%future added value";
export type PromptsTabCatalogQuery$variables = Record<PropertyKey, never>;
export type PromptsTabCatalogQuery$data = {
  readonly prompts: {
    readonly heldBack: ReadonlyArray<{
      readonly bytes: number;
      readonly key: string;
      readonly reason: string;
    }>;
    readonly prompts: ReadonlyArray<{
      readonly authoringIssues: ReadonlyArray<{
        readonly code: PromptAuthoringIssueCode;
        readonly field: string;
        readonly sourceFile: string;
        readonly value: string;
      }>;
      readonly category: string;
      readonly charCount: number;
      readonly description: string;
      readonly effective: string;
      readonly fileExists: boolean;
      readonly filePath: string | null | undefined;
      readonly fileValue: string | null | undefined;
      readonly hasOverride: boolean;
      readonly key: string;
      readonly operatorSurface: PromptOperatorSurface;
      readonly overrideDefaultMoved: boolean;
      readonly overrideValue: string | null | undefined;
      readonly requiredFile: boolean;
      readonly source: PromptSource;
      readonly templateVariables: ReadonlyArray<string>;
    }>;
  };
};
export type PromptsTabCatalogQuery = {
  response: PromptsTabCatalogQuery$data;
  variables: PromptsTabCatalogQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "key",
  "storageKey": null
},
v1 = [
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
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "overrideDefaultMoved",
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
            "name": "operatorSurface",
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
                "name": "code",
                "storageKey": null
              },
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
            "kind": "ScalarField",
            "name": "description",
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
            "name": "overrideValue",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "filePath",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "fileExists",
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
            "name": "hasOverride",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "charCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "requiredFile",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "templateVariables",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "PromptHeldBack",
        "kind": "LinkedField",
        "name": "heldBack",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "bytes",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reason",
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "PromptsTabCatalogQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PromptsTabCatalogQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "ffddbd838087d416f4f8051ab92143a8",
    "id": "a45513492d7e76723671b7f60f9fb853c40b721f2459fa4ff0317e92bfe60fbe",
    "metadata": {},
    "name": "PromptsTabCatalogQuery",
    "operationKind": "query",
    "text": "query PromptsTabCatalogQuery {\n  prompts {\n    prompts {\n      key\n      overrideDefaultMoved\n      category\n      operatorSurface\n      authoringIssues {\n        code\n        field\n        value\n        sourceFile\n      }\n      description\n      effective\n      fileValue\n      overrideValue\n      filePath\n      fileExists\n      source\n      hasOverride\n      charCount\n      requiredFile\n      templateVariables\n    }\n    heldBack {\n      key\n      bytes\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "9667811f5467e58a83ab584c242b00b7";

export default node;
