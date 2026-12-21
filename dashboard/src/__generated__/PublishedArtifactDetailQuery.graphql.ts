/**
 * @generated SignedSource<<df790652677258c937d5d4d368921c29>>
 * @relayHash 30cdfda89970e047e9ef60951eff385e
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 442d34e98ec810f6ffdc875b510aab844af7dfb2426d8fd74af29bac65aabab7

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
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "artifactId",
  "storageKey": null
},
v5 = [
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
v6 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "message",
    "storageKey": null
  }
],
v7 = [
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
            "concreteType": "PublishedArtifact",
            "kind": "LinkedField",
            "name": "publishedArtifact",
            "plural": false,
            "selections": [
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "url",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PublishedArtifactRevision",
            "kind": "LinkedField",
            "name": "selectedRevision",
            "plural": false,
            "selections": (v5/*:: as any*/),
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
            "selections": (v5/*:: as any*/),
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
        "selections": (v6/*:: as any*/),
        "type": "PublishedArtifactInvalidRequest",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v6/*:: as any*/),
        "type": "PublishedArtifactWorkspaceMismatch",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v6/*:: as any*/),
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
    "selections": (v7/*:: as any*/),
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
    "selections": (v7/*:: as any*/)
  },
  "params": {
    "cacheID": "30cdfda89970e047e9ef60951eff385e",
    "id": "442d34e98ec810f6ffdc875b510aab844af7dfb2426d8fd74af29bac65aabab7",
    "metadata": {},
    "name": "PublishedArtifactDetailQuery",
    "operationKind": "query",
    "text": "query PublishedArtifactDetailQuery(\n  $artifactId: String!\n  $revision: Int\n  $expectedBasePath: String\n  $expectedMascRoot: String\n) {\n  publishedArtifact(artifactId: $artifactId, revision: $revision, expectedBasePath: $expectedBasePath, expectedMascRoot: $expectedMascRoot) {\n    __typename\n    ... on PublishedArtifactDocument {\n      publishedArtifact {\n        artifactId\n        url\n      }\n      selectedRevision {\n        revision\n        title\n        summary\n        format\n        author\n        createdAt\n        body {\n          sha256\n          bytes\n        }\n        taskId\n        goalId\n      }\n      content\n      mediaRefs\n      revisions {\n        revision\n        title\n        summary\n        format\n        author\n        createdAt\n        body {\n          sha256\n          bytes\n        }\n        taskId\n        goalId\n      }\n      shared\n      shareVersion\n      workspaceMatched\n    }\n    ... on PublishedArtifactNotFound {\n      artifactId\n    }\n    ... on PublishedArtifactInvalidRequest {\n      message\n    }\n    ... on PublishedArtifactWorkspaceMismatch {\n      message\n    }\n    ... on PublishedArtifactUnavailable {\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "8c34fe863093b4e9aa2606b0c8b78391";

export default node;
