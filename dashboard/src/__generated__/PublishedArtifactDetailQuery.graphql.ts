/**
 * @generated SignedSource<<a9c804247b73f33a8abd81851bace785>>
 * @relayHash 3b266fc56add3ba8d66948f3b0f1cb99
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 7349b6646f9b683b3eaed2fd3fe0d08d7c0a77fdc3cbe94329c4117a6bbf8462

import { ConcreteRequest } from 'relay-runtime';
export type PublishedArtifactFormat = "HTML" | "MARKDOWN" | "%future added value";
export type PublishedArtifactDetailQuery$variables = {
  artifactId: string;
  expectedBasePath?: string | null | undefined;
  expectedMascRoot?: string | null | undefined;
  revision?: number | null | undefined;
};
export type PublishedArtifactDetailQuery$data = {
  readonly publishedArtifact: {
    readonly __typename: "PublishedArtifactDocument";
    readonly content: string;
    readonly mediaRefs: ReadonlyArray<string>;
    readonly publishedArtifact: {
      readonly artifactId: string;
      readonly url: string;
    };
    readonly revisions: ReadonlyArray<{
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
    }>;
    readonly selectedRevision: {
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
    readonly shareVersion: number;
    readonly shared: boolean;
    readonly workspaceMatched: boolean;
  } | {
    readonly __typename: "PublishedArtifactInvalidRequest";
    readonly message: string;
  } | {
    readonly __typename: "PublishedArtifactNotFound";
    readonly artifactId: string;
  } | {
    readonly __typename: "PublishedArtifactUnavailable";
    readonly message: string;
  } | {
    readonly __typename: "PublishedArtifactWorkspaceMismatch";
    readonly message: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PublishedArtifactDetailQuery = {
  response: PublishedArtifactDetailQuery$data;
  variables: PublishedArtifactDetailQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "artifactId"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "expectedBasePath"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "expectedMascRoot"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "revision"
},
v4 = [
  {
    "kind": "Variable",
    "name": "artifactId",
    "variableName": "artifactId"
  },
  {
    "kind": "Variable",
    "name": "expectedBasePath",
    "variableName": "expectedBasePath"
  },
  {
    "kind": "Variable",
    "name": "expectedMascRoot",
    "variableName": "expectedMascRoot"
  },
  {
    "kind": "Variable",
    "name": "revision",
    "variableName": "revision"
  }
],
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "artifactId",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "url",
  "storageKey": null
},
v8 = [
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
v9 = {
  "alias": null,
  "args": null,
  "concreteType": "PublishedArtifactRevision",
  "kind": "LinkedField",
  "name": "selectedRevision",
  "plural": false,
  "selections": (v8/*:: as any*/),
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "content",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "mediaRefs",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "concreteType": "PublishedArtifactRevision",
  "kind": "LinkedField",
  "name": "revisions",
  "plural": true,
  "selections": (v8/*:: as any*/),
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "shared",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "shareVersion",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "workspaceMatched",
  "storageKey": null
},
v16 = {
  "kind": "InlineFragment",
  "selections": [
    (v6/*:: as any*/)
  ],
  "type": "PublishedArtifactNotFound",
  "abstractKey": null
},
v17 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "message",
    "storageKey": null
  }
],
v18 = {
  "kind": "InlineFragment",
  "selections": (v17/*:: as any*/),
  "type": "PublishedArtifactInvalidRequest",
  "abstractKey": null
},
v19 = {
  "kind": "InlineFragment",
  "selections": (v17/*:: as any*/),
  "type": "PublishedArtifactWorkspaceMismatch",
  "abstractKey": null
},
v20 = {
  "kind": "InlineFragment",
  "selections": (v17/*:: as any*/),
  "type": "PublishedArtifactUnavailable",
  "abstractKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "PublishedArtifactDetailQuery",
    "selections": [
      {
        "alias": null,
        "args": (v4/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "publishedArtifact",
        "plural": false,
        "selections": [
          (v5/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "PublishedArtifact",
                "kind": "LinkedField",
                "name": "publishedArtifact",
                "plural": false,
                "selections": [
                  (v6/*:: as any*/),
                  (v7/*:: as any*/)
                ],
                "storageKey": null
              },
              (v9/*:: as any*/),
              (v10/*:: as any*/),
              (v11/*:: as any*/),
              (v12/*:: as any*/),
              (v13/*:: as any*/),
              (v14/*:: as any*/),
              (v15/*:: as any*/)
            ],
            "type": "PublishedArtifactDocument",
            "abstractKey": null
          },
          (v16/*:: as any*/),
          (v18/*:: as any*/),
          (v19/*:: as any*/),
          (v20/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v3/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "PublishedArtifactDetailQuery",
    "selections": [
      {
        "alias": null,
        "args": (v4/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "publishedArtifact",
        "plural": false,
        "selections": [
          (v5/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "PublishedArtifact",
                "kind": "LinkedField",
                "name": "publishedArtifact",
                "plural": false,
                "selections": [
                  (v6/*:: as any*/),
                  (v7/*:: as any*/),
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
              (v9/*:: as any*/),
              (v10/*:: as any*/),
              (v11/*:: as any*/),
              (v12/*:: as any*/),
              (v13/*:: as any*/),
              (v14/*:: as any*/),
              (v15/*:: as any*/)
            ],
            "type": "PublishedArtifactDocument",
            "abstractKey": null
          },
          (v16/*:: as any*/),
          (v18/*:: as any*/),
          (v19/*:: as any*/),
          (v20/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "3b266fc56add3ba8d66948f3b0f1cb99",
    "id": "7349b6646f9b683b3eaed2fd3fe0d08d7c0a77fdc3cbe94329c4117a6bbf8462",
    "metadata": {},
    "name": "PublishedArtifactDetailQuery",
    "operationKind": "query",
    "text": "query PublishedArtifactDetailQuery(\n  $artifactId: String!\n  $revision: Int\n  $expectedBasePath: String\n  $expectedMascRoot: String\n) {\n  publishedArtifact(artifactId: $artifactId, revision: $revision, expectedBasePath: $expectedBasePath, expectedMascRoot: $expectedMascRoot) {\n    __typename\n    ... on PublishedArtifactDocument {\n      publishedArtifact {\n        artifactId\n        url\n        id\n      }\n      selectedRevision {\n        revision\n        title\n        summary\n        format\n        author\n        createdAt\n        body {\n          sha256\n          bytes\n        }\n        taskId\n        goalId\n      }\n      content\n      mediaRefs\n      revisions {\n        revision\n        title\n        summary\n        format\n        author\n        createdAt\n        body {\n          sha256\n          bytes\n        }\n        taskId\n        goalId\n      }\n      shared\n      shareVersion\n      workspaceMatched\n    }\n    ... on PublishedArtifactNotFound {\n      artifactId\n    }\n    ... on PublishedArtifactInvalidRequest {\n      message\n    }\n    ... on PublishedArtifactWorkspaceMismatch {\n      message\n    }\n    ... on PublishedArtifactUnavailable {\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "8c34fe863093b4e9aa2606b0c8b78391";

export default node;
