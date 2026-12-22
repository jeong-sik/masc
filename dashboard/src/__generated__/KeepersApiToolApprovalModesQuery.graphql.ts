/**
 * @generated SignedSource<<1eed72d6414c08d45a31441f64591f13>>
 * @relayHash 14c61708cf80af85a5b26c41e8630eab
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d6a45d092efc244b8f218795c3c959009670bed3c50e4f2e209e6dbdf0c83025

import { ConcreteRequest } from 'relay-runtime';
export type KeeperToolApprovalMode = "AUTO" | "YOLO" | "%future added value";
export type KeepersApiToolApprovalModesQuery$variables = Record<PropertyKey, never>;
export type KeepersApiToolApprovalModesQuery$data = {
  readonly keeperToolApprovalModes: {
    readonly defaultMode: KeeperToolApprovalMode;
    readonly overrides: ReadonlyArray<{
      readonly keeper: string;
      readonly mode: KeeperToolApprovalMode;
    }>;
    readonly restoreError: string | null | undefined;
  };
};
export type KeepersApiToolApprovalModesQuery = {
  response: KeepersApiToolApprovalModesQuery$data;
  variables: KeepersApiToolApprovalModesQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "KeeperToolApprovalModes",
    "kind": "LinkedField",
    "name": "keeperToolApprovalModes",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "defaultMode",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperToolApprovalModeOverride",
        "kind": "LinkedField",
        "name": "overrides",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keeper",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "mode",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "restoreError",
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
    "name": "KeepersApiToolApprovalModesQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeepersApiToolApprovalModesQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "14c61708cf80af85a5b26c41e8630eab",
    "id": "d6a45d092efc244b8f218795c3c959009670bed3c50e4f2e209e6dbdf0c83025",
    "metadata": {},
    "name": "KeepersApiToolApprovalModesQuery",
    "operationKind": "query",
    "text": "query KeepersApiToolApprovalModesQuery {\n  keeperToolApprovalModes {\n    defaultMode\n    overrides {\n      keeper\n      mode\n    }\n    restoreError\n  }\n}\n"
  }
};
})();

(node as any).hash = "8c6886b1cdbcefe952d62d4a904f44ce";

export default node;
