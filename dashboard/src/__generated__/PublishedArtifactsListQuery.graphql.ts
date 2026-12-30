/**
 * @generated SignedSource<<aeb4b7ffbe644154c30df16b52390add>>
 * @relayHash 084b300d9c4721b6ccaba4497f02f2ff
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ae7d3e5b3c1208cd476c556a4ed96e60abe8da0ab91019e2236c22234c2212fc

import { ConcreteRequest } from 'relay-runtime';
export type PublishedArtifactFormat = "HTML" | "HTML_WITH_SCRIPTS" | "MARKDOWN" | "%future added value";
export type PublishedArtifactsListQuery$variables = Record<PropertyKey, never>;
export type PublishedArtifactsListQuery$data = {
  readonly publishedArtifacts: {
    readonly __typename: "PublishedArtifactsListing";
    readonly diagnostics: ReadonlyArray<{
      readonly error: string;
      readonly file: string;
    }>;
    readonly publishedArtifacts: ReadonlyArray<{
      readonly artifactId: string;
      readonly latestRevision: {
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
      };
      readonly url: string;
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
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "artifactId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "url",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "concreteType": "PublishedArtifactRevision",
  "kind": "LinkedField",
  "name": "latestRevision",
  "plural": false,
  "selections": [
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
v4 = {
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
},
v5 = {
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
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "PublishedArtifactsListQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "publishedArtifacts",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "PublishedArtifact",
                "kind": "LinkedField",
                "name": "publishedArtifacts",
                "plural": true,
                "selections": [
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  (v3/*:: as any*/)
                ],
                "storageKey": null
              },
              (v4/*:: as any*/)
            ],
            "type": "PublishedArtifactsListing",
            "abstractKey": null
          },
          (v5/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PublishedArtifactsListQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "publishedArtifacts",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "PublishedArtifact",
                "kind": "LinkedField",
                "name": "publishedArtifacts",
                "plural": true,
                "selections": [
                  (v1/*:: as any*/),
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "id",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              (v4/*:: as any*/)
            ],
            "type": "PublishedArtifactsListing",
            "abstractKey": null
          },
          (v5/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "084b300d9c4721b6ccaba4497f02f2ff",
    "id": "ae7d3e5b3c1208cd476c556a4ed96e60abe8da0ab91019e2236c22234c2212fc",
    "metadata": {},
    "name": "PublishedArtifactsListQuery",
    "operationKind": "query",
    "text": "query PublishedArtifactsListQuery {\n  publishedArtifacts {\n    __typename\n    ... on PublishedArtifactsListing {\n      publishedArtifacts {\n        artifactId\n        url\n        latestRevision {\n          revision\n          title\n          summary\n          format\n          author\n          createdAt\n          body {\n            sha256\n            bytes\n          }\n          taskId\n          goalId\n        }\n        id\n      }\n      diagnostics {\n        file\n        error\n      }\n    }\n    ... on PublishedArtifactsUnavailable {\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "02f3a10af5c7e07f893505a62f6f75d6";

export default node;
