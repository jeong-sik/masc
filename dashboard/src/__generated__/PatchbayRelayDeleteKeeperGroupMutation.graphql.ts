/**
 * @generated SignedSource<<dd279b589efd9d1294adbf5f2dccc3e2>>
 * @relayHash 49e3af88b386eb75978dd88d9be9eb3a
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 56dd8d2d254ff6a49dbb7ba0aaf4359d17dd8f399e29381713662dcb6a1451ba

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayRelayDeleteKeeperGroupMutation$variables = {
  id: string;
};
export type PatchbayRelayDeleteKeeperGroupMutation$data = {
  readonly deleteKeeperGroup: {
    readonly __typename: "DeleteKeeperGroupSuccess";
    readonly id: string;
  } | {
    readonly __typename: "GroupHasMembers";
    readonly id: string;
    readonly members: ReadonlyArray<string>;
  } | {
    readonly __typename: "KeeperGroupNotFound";
    readonly id: string;
  } | {
    readonly __typename: "KeeperGroupValidationFailure";
    readonly reason: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PatchbayRelayDeleteKeeperGroupMutation = {
  response: PatchbayRelayDeleteKeeperGroupMutation$data;
  variables: PatchbayRelayDeleteKeeperGroupMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "id"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v2 = [
  (v1/*:: as any*/)
],
v3 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "id",
        "variableName": "id"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "deleteKeeperGroup",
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
        "selections": (v2/*:: as any*/),
        "type": "DeleteKeeperGroupSuccess",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "members",
            "storageKey": null
          }
        ],
        "type": "GroupHasMembers",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v2/*:: as any*/),
        "type": "KeeperGroupNotFound",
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
    "name": "PatchbayRelayDeleteKeeperGroupMutation",
    "selections": (v3/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PatchbayRelayDeleteKeeperGroupMutation",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "49e3af88b386eb75978dd88d9be9eb3a",
    "id": "56dd8d2d254ff6a49dbb7ba0aaf4359d17dd8f399e29381713662dcb6a1451ba",
    "metadata": {},
    "name": "PatchbayRelayDeleteKeeperGroupMutation",
    "operationKind": "mutation",
    "text": "mutation PatchbayRelayDeleteKeeperGroupMutation(\n  $id: String!\n) {\n  deleteKeeperGroup(id: $id) {\n    __typename\n    ... on DeleteKeeperGroupSuccess {\n      id\n    }\n    ... on GroupHasMembers {\n      id\n      members\n    }\n    ... on KeeperGroupNotFound {\n      id\n    }\n    ... on KeeperGroupValidationFailure {\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "4772f06e963ae1c65debb582fd0e917d";

export default node;
