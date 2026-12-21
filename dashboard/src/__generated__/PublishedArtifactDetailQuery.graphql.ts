/**
 * @generated SignedSource<<1d4ca4b3d915d83b89df3b5809d39211>>
 * @relayHash 268c53a629adb566c69c9b430ae0af64
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 1bb825cdbdcf6f6fb58cd6e35a69ee3502af702dba0ad3972b83fa7d6fd4e794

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
    readonly artifact: {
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
    };
    readonly content: string;
    readonly mediaRefs: ReadonlyArray<string>;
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
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "artifactId",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "summary",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "format",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "author",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAt",
  "storageKey": null
},
v11 = {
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
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "taskId",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "goalId",
  "storageKey": null
},
v14 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "message",
    "storageKey": null
  }
],
v15 = [
  {
    "alias": null,
    "args": [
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
    "concreteType": null,
    "kind": "LinkedField",
    "name": "publishedArtifact",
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
            "name": "artifact",
            "plural": false,
            "selections": [
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "url",
                "storageKey": null
              },
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v7/*:: as any*/),
              (v8/*:: as any*/),
              (v9/*:: as any*/),
              (v10/*:: as any*/),
              (v11/*:: as any*/),
              (v12/*:: as any*/),
              (v13/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "content",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "mediaRefs",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PublishedArtifactRevision",
            "kind": "LinkedField",
            "name": "revisions",
            "plural": true,
            "selections": [
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v7/*:: as any*/),
              (v8/*:: as any*/),
              (v9/*:: as any*/),
              (v10/*:: as any*/),
              (v11/*:: as any*/),
              (v12/*:: as any*/),
              (v13/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "shared",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "shareVersion",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "workspaceMatched",
            "storageKey": null
          }
        ],
        "type": "PublishedArtifactDocument",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v4/*:: as any*/)
        ],
        "type": "PublishedArtifactNotFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v14/*:: as any*/),
        "type": "PublishedArtifactInvalidRequest",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v14/*:: as any*/),
        "type": "PublishedArtifactWorkspaceMismatch",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v14/*:: as any*/),
        "type": "PublishedArtifactUnavailable",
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
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "PublishedArtifactDetailQuery",
    "selections": (v15/*:: as any*/),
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
    "selections": (v15/*:: as any*/)
  },
  "params": {
    "cacheID": "268c53a629adb566c69c9b430ae0af64",
    "id": "1bb825cdbdcf6f6fb58cd6e35a69ee3502af702dba0ad3972b83fa7d6fd4e794",
    "metadata": {},
    "name": "PublishedArtifactDetailQuery",
    "operationKind": "query",
    "text": "query PublishedArtifactDetailQuery(\n  $artifactId: String!\n  $revision: Int\n  $expectedBasePath: String\n  $expectedMascRoot: String\n) {\n  publishedArtifact(artifactId: $artifactId, revision: $revision, expectedBasePath: $expectedBasePath, expectedMascRoot: $expectedMascRoot) {\n    __typename\n    ... on PublishedArtifactDocument {\n      artifact {\n        artifactId\n        url\n        revision\n        title\n        summary\n        format\n        author\n        createdAt\n        body {\n          sha256\n          bytes\n        }\n        taskId\n        goalId\n      }\n      content\n      mediaRefs\n      revisions {\n        revision\n        title\n        summary\n        format\n        author\n        createdAt\n        body {\n          sha256\n          bytes\n        }\n        taskId\n        goalId\n      }\n      shared\n      shareVersion\n      workspaceMatched\n    }\n    ... on PublishedArtifactNotFound {\n      artifactId\n    }\n    ... on PublishedArtifactInvalidRequest {\n      message\n    }\n    ... on PublishedArtifactWorkspaceMismatch {\n      message\n    }\n    ... on PublishedArtifactUnavailable {\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "cc79cdfc822cce4084c7181b08005101";

export default node;
