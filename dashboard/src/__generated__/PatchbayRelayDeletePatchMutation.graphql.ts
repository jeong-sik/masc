/**
 * @generated SignedSource<<234f356adae3ccafb5a426469909b805>>
 * @relayHash d072cce2915eb13ab8b88b49998623b9
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 4ffefc63cd5bebd2195ed267c85d17c8eb87c7c57cc09aa4148d3d67a2311589

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayRelayDeletePatchMutation$variables = {
  expectedRevision: string;
  id: string;
};
export type PatchbayRelayDeletePatchMutation$data = {
  readonly deletePatch: {
    readonly __typename: "DeletePatchSuccess";
    readonly id: string;
  } | {
    readonly __typename: "PatchAuthorityDenied";
    readonly reason: string;
  } | {
    readonly __typename: "PatchNotFound";
    readonly id: string;
  } | {
    readonly __typename: "PatchRevisionConflict";
    readonly id: string;
  } | {
    readonly __typename: "PatchStorageFailure";
    readonly reason: string;
  } | {
    readonly __typename: "PatchValidationFailure";
    readonly reason: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PatchbayRelayDeletePatchMutation = {
  response: PatchbayRelayDeletePatchMutation$data;
  variables: PatchbayRelayDeletePatchMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "expectedRevision"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "id"
},
v2 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "id",
    "storageKey": null
  }
],
v3 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reason",
    "storageKey": null
  }
],
v4 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "expectedRevision",
        "variableName": "expectedRevision"
      },
      {
        "kind": "Variable",
        "name": "id",
        "variableName": "id"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "deletePatch",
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
        "type": "DeletePatchSuccess",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v2/*:: as any*/),
        "type": "PatchNotFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v3/*:: as any*/),
        "type": "PatchAuthorityDenied",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v2/*:: as any*/),
        "type": "PatchRevisionConflict",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v3/*:: as any*/),
        "type": "PatchValidationFailure",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v3/*:: as any*/),
        "type": "PatchStorageFailure",
        "abstractKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "PatchbayRelayDeletePatchMutation",
    "selections": (v4/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "PatchbayRelayDeletePatchMutation",
    "selections": (v4/*:: as any*/)
  },
  "params": {
    "cacheID": "d072cce2915eb13ab8b88b49998623b9",
    "id": "4ffefc63cd5bebd2195ed267c85d17c8eb87c7c57cc09aa4148d3d67a2311589",
    "metadata": {},
    "name": "PatchbayRelayDeletePatchMutation",
    "operationKind": "mutation",
    "text": "mutation PatchbayRelayDeletePatchMutation(\n  $id: String!\n  $expectedRevision: String!\n) {\n  deletePatch(id: $id, expectedRevision: $expectedRevision) {\n    __typename\n    ... on DeletePatchSuccess {\n      id\n    }\n    ... on PatchNotFound {\n      id\n    }\n    ... on PatchAuthorityDenied {\n      reason\n    }\n    ... on PatchRevisionConflict {\n      id\n    }\n    ... on PatchValidationFailure {\n      reason\n    }\n    ... on PatchStorageFailure {\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "e35b8dd1979df911b478c4c7768857de";

export default node;
