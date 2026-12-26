/**
 * @generated SignedSource<<20b9c35be64f0d13fc5e342569c96b26>>
 * @relayHash 1c5b42e5d005e886200b4e26af4cd597
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 76c0accd5b129997ba1a73d2ab15e876a08529b6782f1b9eae184fcad080a238

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayRelayCreateKeeperGroupMutation$variables = {
  id: string;
};
export type PatchbayRelayCreateKeeperGroupMutation$data = {
  readonly saveKeeperGroup: {
    readonly __typename: "KeeperGroupValidationFailure";
    readonly reason: string;
  } | {
    readonly __typename: "SaveKeeperGroupSuccess";
    readonly group: {
      readonly id: string;
    };
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PatchbayRelayCreateKeeperGroupMutation = {
  response: PatchbayRelayCreateKeeperGroupMutation$data;
  variables: PatchbayRelayCreateKeeperGroupMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "id"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Literal",
        "name": "createOnly",
        "value": true
      },
      {
        "kind": "Literal",
        "name": "description",
        "value": ""
      },
      {
        "kind": "Literal",
        "name": "goals",
        "value": ([]/*:: as any*/)
      },
      {
        "kind": "Variable",
        "name": "id",
        "variableName": "id"
      },
      {
        "kind": "Literal",
        "name": "instructions",
        "value": ""
      },
      {
        "kind": "Variable",
        "name": "name",
        "variableName": "id"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "saveKeeperGroup",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "__typename",
        "storageKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayGroup",
            "kind": "LinkedField",
            "name": "group",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "id",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "SaveKeeperGroupSuccess",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reason",
            "storageKey": null
          }
        ],
        "type": "KeeperGroupValidationFailure",
        "abstractKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "PatchbayRelayCreateKeeperGroupMutation",
    "selections": (v1/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PatchbayRelayCreateKeeperGroupMutation",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "1c5b42e5d005e886200b4e26af4cd597",
    "id": "76c0accd5b129997ba1a73d2ab15e876a08529b6782f1b9eae184fcad080a238",
    "metadata": {},
    "name": "PatchbayRelayCreateKeeperGroupMutation",
    "operationKind": "mutation",
    "text": "mutation PatchbayRelayCreateKeeperGroupMutation(\n  $id: String!\n) {\n  saveKeeperGroup(id: $id, name: $id, createOnly: true, description: \"\", instructions: \"\", goals: []) {\n    __typename\n    ... on SaveKeeperGroupSuccess {\n      group {\n        id\n      }\n    }\n    ... on KeeperGroupValidationFailure {\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "167f2dc998ef51b7137fc8f9245601e8";

export default node;
