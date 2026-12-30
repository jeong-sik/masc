/**
 * @generated SignedSource<<c26e2eac04ad725c36e078fbde0b23c0>>
 * @relayHash e0029e0d39e31b111d9cd18b26b6bad8
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ac7c3bc6bacb41f1c65b4919428cbc8c5793132cc788aaa33b2eeaee73d27925

import { ConcreteRequest } from 'relay-runtime';
export type PublishedArtifactFormat = "HTML" | "HTML_WITH_SCRIPTS" | "MARKDOWN" | "%future added value";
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
    readonly shareUrl: string | null | undefined;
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
  "name": "shareUrl",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "workspaceMatched",
  "storageKey": null
},
v17 = {
  "kind": "InlineFragment",
  "selections": [
    (v6/*:: as any*/)
  ],
  "type": "PublishedArtifactNotFound",
  "abstractKey": null
},
v18 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "message",
    "storageKey": null
  }
],
v19 = {
  "kind": "InlineFragment",
  "selections": (v18/*:: as any*/),
  "type": "PublishedArtifactInvalidRequest",
  "abstractKey": null
},
v20 = {
  "kind": "InlineFragment",
  "selections": (v18/*:: as any*/),
  "type": "PublishedArtifactWorkspaceMismatch",
  "abstractKey": null
},
v21 = {
  "kind": "InlineFragment",
  "selections": (v18/*:: as any*/),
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
              (v15/*:: as any*/),
              (v16/*:: as any*/)
            ],
            "type": "PublishedArtifactDocument",
            "abstractKey": null
          },
          (v17/*:: as any*/),
          (v19/*:: as any*/),
          (v20/*:: as any*/),
          (v21/*:: as any*/)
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
              (v15/*:: as any*/),
              (v16/*:: as any*/)
            ],
            "type": "PublishedArtifactDocument",
            "abstractKey": null
          },
          (v17/*:: as any*/),
          (v19/*:: as any*/),
          (v20/*:: as any*/),
          (v21/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "e0029e0d39e31b111d9cd18b26b6bad8",
    "id": "ac7c3bc6bacb41f1c65b4919428cbc8c5793132cc788aaa33b2eeaee73d27925",
    "metadata": {},
    "name": "PublishedArtifactDetailQuery",
    "operationKind": "query",
    "text": "query PublishedArtifactDetailQuery(\n  $artifactId: String!\n  $revision: Int\n  $expectedBasePath: String\n  $expectedMascRoot: String\n) {\n  publishedArtifact(artifactId: $artifactId, revision: $revision, expectedBasePath: $expectedBasePath, expectedMascRoot: $expectedMascRoot) {\n    __typename\n    ... on PublishedArtifactDocument {\n      publishedArtifact {\n        artifactId\n        url\n        id\n      }\n      selectedRevision {\n        revision\n        title\n        summary\n        format\n        author\n        createdAt\n        body {\n          sha256\n          bytes\n        }\n        taskId\n        goalId\n      }\n      content\n      mediaRefs\n      revisions {\n        revision\n        title\n        summary\n        format\n        author\n        createdAt\n        body {\n          sha256\n          bytes\n        }\n        taskId\n        goalId\n      }\n      shared\n      shareVersion\n      shareUrl\n      workspaceMatched\n    }\n    ... on PublishedArtifactNotFound {\n      artifactId\n    }\n    ... on PublishedArtifactInvalidRequest {\n      message\n    }\n    ... on PublishedArtifactWorkspaceMismatch {\n      message\n    }\n    ... on PublishedArtifactUnavailable {\n      message\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "0a3818461182b3a2dd4cdb9d17dc4381";

export default node;
