/**
 * @generated SignedSource<<61eb84eb9d5614d110f536741f44a306>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type WikiTabLogQuery$variables = {
  limit?: number | null | undefined;
};
export type WikiTabLogQuery$data = {
  readonly wikiLog: {
    readonly entries: ReadonlyArray<{
      readonly action: string;
      readonly author: string | null | undefined;
      readonly idx: number;
      readonly note: string | null | undefined;
      readonly page: string;
      readonly revision: number;
      readonly writtenAt: number;
    }>;
    readonly limit: number;
    readonly totalLines: number;
    readonly unknownAction: number;
    readonly unreadableLine: number;
  };
};
export type WikiTabLogQuery = {
  response: WikiTabLogQuery$data;
  variables: WikiTabLogQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "limit"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "limit",
        "variableName": "limit"
      }
    ],
    "concreteType": "WikiLog",
    "kind": "LinkedField",
    "name": "wikiLog",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "totalLines",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "unknownAction",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "unreadableLine",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "limit",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WikiLogEntry",
        "kind": "LinkedField",
        "name": "entries",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "idx",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "writtenAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "action",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "revision",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "page",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "author",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "note",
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
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "WikiTabLogQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "WikiTabLogQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "3591683d3f1c597b63a29610d0882498",
    "id": null,
    "metadata": {},
    "name": "WikiTabLogQuery",
    "operationKind": "query",
    "text": "query WikiTabLogQuery(\n  $limit: Int\n) {\n  wikiLog(limit: $limit) {\n    totalLines\n    unknownAction\n    unreadableLine\n    limit\n    entries {\n      idx\n      writtenAt\n      action\n      revision\n      page\n      author\n      note\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "d030dcaa257196c3865290ec897f7f4f";

export default node;
