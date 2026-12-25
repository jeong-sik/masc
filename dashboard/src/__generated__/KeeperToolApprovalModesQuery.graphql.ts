/**
 * @generated SignedSource<<f5b039cd19c4ff4c818c34f76f2203bd>>
 * @relayHash 628982745dbdd2ea90df2489d830256b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d9b52f0a50ebea2ca367c3ece16c444b62ab98d959f612798be84a9c7c157d6f

import { ConcreteRequest } from 'relay-runtime';
export type KeeperToolApprovalMode = "AUTO" | "YOLO" | "%future added value";
export type KeeperToolApprovalModesQuery$variables = Record<PropertyKey, never>;
export type KeeperToolApprovalModesQuery$data = {
  readonly keeperToolApprovalModes: {
    readonly defaultMode: KeeperToolApprovalMode;
    readonly overrides: ReadonlyArray<{
      readonly keeper: string;
      readonly mode: KeeperToolApprovalMode;
    }>;
    readonly restoreError: string | null | undefined;
  };
};
export type KeeperToolApprovalModesQuery = {
  response: KeeperToolApprovalModesQuery$data;
  variables: KeeperToolApprovalModesQuery$variables;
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
    "name": "KeeperToolApprovalModesQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeeperToolApprovalModesQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "628982745dbdd2ea90df2489d830256b",
    "id": "d9b52f0a50ebea2ca367c3ece16c444b62ab98d959f612798be84a9c7c157d6f",
    "metadata": {},
    "name": "KeeperToolApprovalModesQuery",
    "operationKind": "query",
    "text": "query KeeperToolApprovalModesQuery {\n  keeperToolApprovalModes {\n    defaultMode\n    overrides {\n      keeper\n      mode\n    }\n    restoreError\n  }\n}\n"
  }
};
})();

(node as any).hash = "a94c0041591062b6b460d3f831b39c14";

export default node;
