/**
 * @generated SignedSource<<7e6bd03c8b77f1ef7a64fcd7ecf2fee9>>
 * @relayHash f7d5386e6777d36e07fd59333af3c9a6
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 23dfa2cf61c97b8bf5478c1ec585ffc003c7dc35ac58021ea5a66d81bf4c7a79

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayRelaySetKeeperGroupMutation$variables = {
  groupId?: string | null | undefined;
  keeperName: string;
};
export type PatchbayRelaySetKeeperGroupMutation$data = {
  readonly setKeeperGroup: {
    readonly __typename: "KeeperGroupNotFound";
    readonly id: string;
  } | {
    readonly __typename: "KeeperGroupValidationFailure";
    readonly reason: string;
  } | {
    readonly __typename: "KeeperProfileNotFound";
    readonly keeperName: string;
  } | {
    readonly __typename: "SetKeeperGroupSuccess";
    readonly groupId: string | null | undefined;
    readonly keeperName: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PatchbayRelaySetKeeperGroupMutation = {
  response: PatchbayRelaySetKeeperGroupMutation$data;
  variables: PatchbayRelaySetKeeperGroupMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "groupId"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeperName"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "groupId",
        "variableName": "groupId"
      },
      {
        "kind": "Variable",
        "name": "keeperName",
        "variableName": "keeperName"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "setKeeperGroup",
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
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "groupId",
            "storageKey": null
          }
        ],
        "type": "SetKeeperGroupSuccess",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "id",
            "storageKey": null
          }
        ],
        "type": "KeeperGroupNotFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/)
        ],
        "type": "KeeperProfileNotFound",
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
    "name": "PatchbayRelaySetKeeperGroupMutation",
    "selections": (v2/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PatchbayRelaySetKeeperGroupMutation",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "f7d5386e6777d36e07fd59333af3c9a6",
    "id": "23dfa2cf61c97b8bf5478c1ec585ffc003c7dc35ac58021ea5a66d81bf4c7a79",
    "metadata": {},
    "name": "PatchbayRelaySetKeeperGroupMutation",
    "operationKind": "mutation",
    "text": "mutation PatchbayRelaySetKeeperGroupMutation(\n  $groupId: String\n  $keeperName: String!\n) {\n  setKeeperGroup(groupId: $groupId, keeperName: $keeperName) {\n    __typename\n    ... on SetKeeperGroupSuccess {\n      keeperName\n      groupId\n    }\n    ... on KeeperGroupNotFound {\n      id\n    }\n    ... on KeeperProfileNotFound {\n      keeperName\n    }\n    ... on KeeperGroupValidationFailure {\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "73c9ae5c5e0c2fc77cee6bb039bc5608";

export default node;
