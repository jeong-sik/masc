/**
 * @generated SignedSource<<b597a99374f8ae1f8d5d663710714d69>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type PublishedArtifactFormat = "HTML" | "MARKDOWN" | "%future added value";
export type PublishedArtifactsListQuery$variables = Record<PropertyKey, never>;
export type PublishedArtifactsListQuery$data = {
  readonly publishedArtifacts: {
    readonly __typename: "PublishedArtifactsListing";
    readonly artifacts: ReadonlyArray<{
      readonly artifactId: string;
      readonly author: string;
      readonly body: {
        readonly bytes: number;
        readonly sha256: string;
      };
      readonly createdAt: string;
      readonly format: PublishedArtifactFormat;
      readonly goalId: string | null | undefined;
      readonly revision: number;
      readonly summary: string;
      readonly taskId: string | null | undefined;
      readonly title: string;
      readonly url: string;
    }>;
    readonly diagnostics: ReadonlyArray<{
      readonly error: string;
      readonly file: string;
    }>;
  } | {
    readonly __typename: "PublishedArtifactsUnavailable";
    readonly message: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PublishedArtifactsListQuery = {
  response: PublishedArtifactsListQuery$data;
  variables: PublishedArtifactsListQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "publishedArtifacts",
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
            "concreteType": "PublishedArtifactSummary",
            "kind": "LinkedField",
            "name": "artifacts",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "artifactId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "url",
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
                "name": "title",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "summary",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "format",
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
                "name": "createdAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PublishedArtifactBlob",
                "kind": "LinkedField",
                "name": "body",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "sha256",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "bytes",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "taskId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "goalId",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PublishedArtifactDiagnostic",
            "kind": "LinkedField",
            "name": "diagnostics",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "file",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "error",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "PublishedArtifactsListing",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "message",
            "storageKey": null
          }
        ],
        "type": "PublishedArtifactsUnavailable",
        "abstractKey": null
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
    "name": "PublishedArtifactsListQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PublishedArtifactsListQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "19a24e38618487f3a1ae18b976a965b3",
    "id": null,
    "metadata": {},
    "name": "PublishedArtifactsListQuery",
    "operationKind": "query",
    "text": "query PublishedArtifactsListQuery {\n  publishedArtifacts {\n    __typename\n    ... on PublishedArtifactsListing {\n      artifacts {\n        artifactId\n        url\n        revision\n        title\n        summary\n        format\n        author\n        createdAt\n        body {\n          sha256\n          bytes\n        }\n        taskId\n        goalId\n      }\n      diagnostics {\n        file\n        error\n      }\n    }\n    ... on PublishedArtifactsUnavailable {\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "f585ca16c16fe4a912b2e05a99ce6815";

export default node;
