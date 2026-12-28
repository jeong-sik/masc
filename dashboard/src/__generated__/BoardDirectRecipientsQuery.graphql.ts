/**
 * @generated SignedSource<<41aabe28db7f6de4aa7ad8fbfc51d4ca>>
 * @relayHash 5fd33b9b952dd4da39222feac64b8927
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 6956ad446f37546ccf6c0bb8f662dc38a6504327d7344893227ed1ba193de106

import { ConcreteRequest } from 'relay-runtime';
export type BoardDirectRecipientsQuery$variables = {
  body: string;
  title: string;
};
export type BoardDirectRecipientsQuery$data = {
  readonly boardDirectRecipients: {
    readonly __typename: "BoardAudienceTargets";
    readonly targets: ReadonlyArray<string>;
  } | {
    readonly __typename: "BoardDirectRecipientsUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type BoardDirectRecipientsQuery = {
  response: BoardDirectRecipientsQuery$data;
  variables: BoardDirectRecipientsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "body"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "title"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "body",
        "variableName": "body"
      },
      {
        "kind": "Variable",
        "name": "title",
        "variableName": "title"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "boardDirectRecipients",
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
            "kind": "ScalarField",
            "name": "targets",
            "storageKey": null
          }
        ],
        "type": "BoardAudienceTargets",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "detail",
            "storageKey": null
          }
        ],
        "type": "BoardDirectRecipientsUnavailable",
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
    "name": "BoardDirectRecipientsQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "BoardDirectRecipientsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "5fd33b9b952dd4da39222feac64b8927",
    "id": "6956ad446f37546ccf6c0bb8f662dc38a6504327d7344893227ed1ba193de106",
    "metadata": {},
    "name": "BoardDirectRecipientsQuery",
    "operationKind": "query",
    "text": "query BoardDirectRecipientsQuery(\n  $body: String!\n  $title: String!\n) {\n  boardDirectRecipients(body: $body, title: $title) {\n    __typename\n    ... on BoardAudienceTargets {\n      targets\n    }\n    ... on BoardDirectRecipientsUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "c5f5be643ed2a3bb83ac1ea175127b8b";

export default node;
