/**
 * @generated SignedSource<<12a6871e76bb095b6165c4dfeb0abd41>>
 * @relayHash fc3484385fd2e7d3c36db99ddd01006a
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d3f7b36fe8eab185775f95aa5b09e1ae84f339272d5678988233e81d94fda53a

import { ConcreteRequest } from 'relay-runtime';
export type dashboardRuntimeDefaultsQuery$variables = Record<PropertyKey, never>;
export type dashboardRuntimeDefaultsQuery$data = {
  readonly runtimeDefaults: {
    readonly configPath: string | null | undefined;
    readonly defaultMaxContext: number | null | undefined;
    readonly defaultModel: string | null | undefined;
    readonly defaultRuntimeId: string | null | undefined;
    readonly generatedAt: string;
    readonly media: {
      readonly imageGenerator: string | null | undefined;
      readonly visionReader: string | null | undefined;
    };
    readonly runtimes: ReadonlyArray<{
      readonly isDefault: boolean;
      readonly maxContext: number;
      readonly model: string;
      readonly provider: string;
      readonly runtimeId: string;
      readonly supportsImageInput: boolean;
      readonly supportsImageOutput: boolean;
    }>;
  };
};
export type dashboardRuntimeDefaultsQuery = {
  response: dashboardRuntimeDefaultsQuery$data;
  variables: dashboardRuntimeDefaultsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "RuntimeDefaultsSnapshot",
    "kind": "LinkedField",
    "name": "runtimeDefaults",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "generatedAt",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "configPath",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "defaultRuntimeId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "defaultModel",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "defaultMaxContext",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "RuntimeDefaultEntry",
        "kind": "LinkedField",
        "name": "runtimes",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "runtimeId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "provider",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "model",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "maxContext",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "isDefault",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "supportsImageInput",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "supportsImageOutput",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "RuntimeMediaOverrides",
        "kind": "LinkedField",
        "name": "media",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "visionReader",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "imageGenerator",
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
    "name": "dashboardRuntimeDefaultsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "dashboardRuntimeDefaultsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "id": "d3f7b36fe8eab185775f95aa5b09e1ae84f339272d5678988233e81d94fda53a",
    "metadata": {},
    "name": "dashboardRuntimeDefaultsQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "d49ca6fef16885134657142e1d51c004";

export default node;
