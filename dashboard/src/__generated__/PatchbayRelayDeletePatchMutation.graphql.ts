/**
 * @generated SignedSource<<bd2b824f165eb9ea506177d02978ab30>>
 * @relayHash 0ef91782adc0e724268c95000dcae86a
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d147cf338404af0cecc339e7d7b9ab293b1011e210fe3717b0a9acf69d26e454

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
    "cacheID": "0ef91782adc0e724268c95000dcae86a",
    "id": "d147cf338404af0cecc339e7d7b9ab293b1011e210fe3717b0a9acf69d26e454",
    "metadata": {},
    "name": "PatchbayRelayDeletePatchMutation",
    "operationKind": "mutation",
    "text": "mutation PatchbayRelayDeletePatchMutation(\n  $id: String!\n  $expectedRevision: String!\n) {\n  deletePatch(id: $id, expectedRevision: $expectedRevision) {\n    __typename\n    ... on DeletePatchSuccess {\n      id\n    }\n    ... on PatchNotFound {\n      id\n    }\n    ... on PatchAuthorityDenied {\n      reason\n    }\n    ... on PatchValidationFailure {\n      reason\n    }\n    ... on PatchStorageFailure {\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "fe7ea0135c1947bda447d78c9de2f302";

export default node;
