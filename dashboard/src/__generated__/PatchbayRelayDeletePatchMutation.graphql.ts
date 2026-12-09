/**
 * @generated SignedSource<<0e2ef3e89ac60ddd50891c975b7a84e7>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayRelayDeletePatchMutation$variables = {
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
    "args": null,
    "kind": "ScalarField",
    "name": "id",
    "storageKey": null
  }
],
v2 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reason",
    "storageKey": null
  }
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
        "selections": (v1/*:: as any*/),
        "type": "DeletePatchSuccess",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v1/*:: as any*/),
        "type": "PatchNotFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v2/*:: as any*/),
        "type": "PatchAuthorityDenied",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v2/*:: as any*/),
        "type": "PatchValidationFailure",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v2/*:: as any*/),
        "type": "PatchStorageFailure",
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
    "name": "PatchbayRelayDeletePatchMutation",
    "selections": (v3/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PatchbayRelayDeletePatchMutation",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "8f137261bb90454e289049de50516bb9",
    "id": null,
    "metadata": {},
    "name": "PatchbayRelayDeletePatchMutation",
    "operationKind": "mutation",
    "text": "mutation PatchbayRelayDeletePatchMutation(\n  $id: String!\n) {\n  deletePatch(id: $id) {\n    __typename\n    ... on DeletePatchSuccess {\n      id\n    }\n    ... on PatchNotFound {\n      id\n    }\n    ... on PatchAuthorityDenied {\n      reason\n    }\n    ... on PatchValidationFailure {\n      reason\n    }\n    ... on PatchStorageFailure {\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "6cb396fb85d881159ab47d730bae5bfb";

export default node;
