/**
 * @generated SignedSource<<59f085140dc30d88dda0c3e6f623946d>>
 * @relayHash c7f70497b00c6366588338779999c4ac
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 06dc87e758fd40ad96dbc17b1b28409635d35d39a42420dc870ba25f736ae79d

import { ConcreteRequest } from 'relay-runtime';
export type WorldConstitutionMovement = "ADDED" | "REMOVED" | "REPLACED" | "%future added value";
export type WorldConstitutionQuery$variables = Record<PropertyKey, never>;
export type WorldConstitutionQuery$data = {
  readonly worldConstitution: {
    readonly current: ReadonlyArray<number>;
    readonly isolatedLines: ReadonlyArray<number>;
    readonly records: ReadonlyArray<{
      readonly article: {
        readonly articleId: string;
        readonly author: string;
        readonly evidence: ReadonlyArray<{
          readonly boardNodeId: string | null | undefined;
          readonly reference: string;
        }>;
        readonly text: string;
        readonly writtenAt: number;
      } | null | undefined;
      readonly at: number;
      readonly by: string;
      readonly kind: WorldConstitutionMovement;
      readonly previous: ReadonlyArray<number>;
      readonly reason: string | null | undefined;
      readonly sequence: number;
    }>;
    readonly restricted: boolean;
    readonly unreadableLines: ReadonlyArray<number>;
  };
};
export type WorldConstitutionQuery = {
  response: WorldConstitutionQuery$data;
  variables: WorldConstitutionQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "WorldConstitution",
    "kind": "LinkedField",
    "name": "worldConstitution",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "current",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "restricted",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "isolatedLines",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "unreadableLines",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldConstitutionRecord",
        "kind": "LinkedField",
        "name": "records",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "sequence",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "kind",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "by",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "at",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reason",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "previous",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "WorldConstitutionArticle",
            "kind": "LinkedField",
            "name": "article",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "articleId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "text",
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
                "name": "writtenAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "WorldConstitutionCitation",
                "kind": "LinkedField",
                "name": "evidence",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "reference",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "boardNodeId",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "WorldConstitutionQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "WorldConstitutionQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "c7f70497b00c6366588338779999c4ac",
    "id": "06dc87e758fd40ad96dbc17b1b28409635d35d39a42420dc870ba25f736ae79d",
    "metadata": {},
    "name": "WorldConstitutionQuery",
    "operationKind": "query",
    "text": "query WorldConstitutionQuery {\n  worldConstitution {\n    current\n    restricted\n    isolatedLines\n    unreadableLines\n    records {\n      sequence\n      kind\n      by\n      at\n      reason\n      previous\n      article {\n        articleId\n        text\n        author\n        writtenAt\n        evidence {\n          reference\n          boardNodeId\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "30a48fa8be10e132b8ed06b363c163cf";

export default node;
