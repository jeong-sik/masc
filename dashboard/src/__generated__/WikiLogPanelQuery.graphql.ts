/**
 * @generated SignedSource<<0781e4a8b2bf208e222722b55650d95b>>
 * @relayHash 2f6040bfab5100ad828f203eb887348e
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 14434d8cec35fc5904957e375b2ffff34a2efc5a79ce45c68b5f0f8b46af78c3

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type WikiLogPanelQuery$variables = {
  limit?: number | null | undefined;
};
export type WikiLogPanelQuery$data = {
  readonly wikiLog: {
    readonly " $fragmentSpreads": FragmentRefs<"WikiLogPanel_log">;
  };
};
export type WikiLogPanelQuery = {
  response: WikiLogPanelQuery$data;
  variables: WikiLogPanelQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": 100,
    "kind": "LocalArgument",
    "name": "limit"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "limit",
    "variableName": "limit"
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "WikiLogPanelQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "WikiLog",
        "kind": "LinkedField",
        "name": "wikiLog",
        "plural": false,
        "selections": [
          {
            "args": null,
            "kind": "FragmentSpread",
            "name": "WikiLogPanel_log"
          }
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "WikiLogPanelQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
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
    ]
  },
  "params": {
    "cacheID": "2f6040bfab5100ad828f203eb887348e",
    "id": "14434d8cec35fc5904957e375b2ffff34a2efc5a79ce45c68b5f0f8b46af78c3",
    "metadata": {},
    "name": "WikiLogPanelQuery",
    "operationKind": "query",
    "text": "query WikiLogPanelQuery(\n  $limit: Int = 100\n) {\n  wikiLog(limit: $limit) {\n    ...WikiLogPanel_log\n  }\n}\n\nfragment WikiLogPanel_log on WikiLog {\n  totalLines\n  unknownAction\n  unreadableLine\n  limit\n  entries {\n    idx\n    writtenAt\n    action\n    revision\n    page\n    author\n    note\n  }\n}\n"
  }
};
})();

(node as any).hash = "9705ea383a8a1e21a8ccc54143871f17";

export default node;
