/**
 * @generated SignedSource<<fb3816a714eac2ee78832dd25e721f4c>>
 * @relayHash 830b302b801366b7f5be798faa51f323
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 853d4f3b09325040da976f0ba230fc3f5e7f9cdb830dc86ec5489f31f9f0f464

import { ConcreteRequest } from 'relay-runtime';
export type AttachmentMediaKind = "AUDIO" | "DOCUMENT" | "IMAGE" | "VIDEO" | "%future added value";
export type AttachmentOrigin = "CONNECTOR_INBOUND" | "MODEL_GENERATED" | "TOOL_CAPTURE" | "USER_UPLOAD" | "%future added value";
export type BoardPostKind = "AUTOMATION" | "HUMAN" | "SYSTEM" | "%future added value";
export type BoardSortOrder = "DISCUSSED" | "HOT" | "RECENT" | "TRENDING" | "UPDATED" | "%future added value";
export type BoardVisibility = "DIRECT" | "INTERNAL" | "PUBLIC" | "UNLISTED" | "%future added value";
export type BoardVoteDirection = "DOWN" | "UP" | "%future added value";
export type BoardTabPostsQuery$variables = {
  excludeSystem?: boolean | null | undefined;
  hearth?: string | null | undefined;
  limit?: number | null | undefined;
  signalOnly?: boolean | null | undefined;
  sortBy?: BoardSortOrder | null | undefined;
};
export type BoardTabPostsQuery$data = {
  readonly boardPosts: {
    readonly filteredOutCount: number;
    readonly hasMore: boolean;
    readonly posts: ReadonlyArray<{
      readonly attachments: ReadonlyArray<{
        readonly attachmentId: string;
        readonly bytes: number;
        readonly createdAtUnix: number;
        readonly filename: string | null | undefined;
        readonly height: number | null | undefined;
        readonly kind: AttachmentMediaKind;
        readonly mimeType: string;
        readonly origin: AttachmentOrigin;
        readonly retention: string;
        readonly sha256: string;
        readonly url: string;
        readonly width: number | null | undefined;
      }>;
      readonly audience: {
        readonly __typename: "BoardAudienceBroadcast";
        readonly broadcast: boolean;
      } | {
        readonly __typename: "BoardAudienceDiscoverable";
        readonly discoverable: boolean;
      } | {
        readonly __typename: "BoardAudienceTargets";
        readonly targets: ReadonlyArray<string>;
      } | {
        readonly __typename: "BoardAudienceThreadParticipants";
        readonly threadParticipants: boolean;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      } | null | undefined;
      readonly author: string;
      readonly body: string;
      readonly chainDepth: number;
      readonly closed: {
        readonly closedAtIso: string;
        readonly closedBy: string;
        readonly successorId: string | null | undefined;
        readonly summary: string | null | undefined;
      } | null | undefined;
      readonly createdAtIso: string;
      readonly currentVote: BoardVoteDirection | null | undefined;
      readonly hearth: string | null | undefined;
      readonly isSignal: boolean;
      readonly metaJson: string | null | undefined;
      readonly origin: {
        readonly source: string | null | undefined;
        readonly turnRef: string | null | undefined;
      } | null | undefined;
      readonly pinned: boolean;
      readonly postId: string;
      readonly postKind: BoardPostKind;
      readonly reactions: ReadonlyArray<{
        readonly count: number;
        readonly emoji: string;
        readonly reacted: boolean;
      }>;
      readonly replyCount: number;
      readonly successionChainRootId: string | null | undefined;
      readonly supportedReactionEmojis: ReadonlyArray<string>;
      readonly title: string;
      readonly updatedAtIso: string;
      readonly visibility: BoardVisibility;
      readonly votes: number;
    }>;
    readonly signalScanTruncated: boolean;
  };
};
export type BoardTabPostsQuery = {
  response: BoardTabPostsQuery$data;
  variables: BoardTabPostsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "excludeSystem"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "hearth"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "limit"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "signalOnly"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "sortBy"
},
v5 = [
  {
    "kind": "Variable",
    "name": "excludeSystem",
    "variableName": "excludeSystem"
  },
  {
    "kind": "Variable",
    "name": "hearth",
    "variableName": "hearth"
  },
  {
    "kind": "Variable",
    "name": "limit",
    "variableName": "limit"
  },
  {
    "kind": "Variable",
    "name": "signalOnly",
    "variableName": "signalOnly"
  },
  {
    "kind": "Variable",
    "name": "sortBy",
    "variableName": "sortBy"
  }
],
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "hasMore",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "filteredOutCount",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "signalScanTruncated",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postId",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "author",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "body",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "concreteType": "BoardPostOrigin",
  "kind": "LinkedField",
  "name": "origin",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "turnRef",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "source",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "hearth",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postKind",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "visibility",
  "storageKey": null
},
v17 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "audience",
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
          "name": "broadcast",
          "storageKey": null
        }
      ],
      "type": "BoardAudienceBroadcast",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "threadParticipants",
          "storageKey": null
        }
      ],
      "type": "BoardAudienceThreadParticipants",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "discoverable",
          "storageKey": null
        }
      ],
      "type": "BoardAudienceDiscoverable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "pinned",
  "storageKey": null
},
v19 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "votes",
  "storageKey": null
},
v20 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "currentVote",
  "storageKey": null
},
v21 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "replyCount",
  "storageKey": null
},
v22 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAtIso",
  "storageKey": null
},
v23 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "updatedAtIso",
  "storageKey": null
},
v24 = {
  "alias": null,
  "args": null,
  "concreteType": "BoardReactionSummary",
  "kind": "LinkedField",
  "name": "reactions",
  "plural": true,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "emoji",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "count",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "reacted",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v25 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "supportedReactionEmojis",
  "storageKey": null
},
v26 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "attachmentId",
  "storageKey": null
},
v27 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "sha256",
  "storageKey": null
},
v28 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "url",
  "storageKey": null
},
v29 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "mimeType",
  "storageKey": null
},
v30 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v31 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bytes",
  "storageKey": null
},
v32 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "width",
  "storageKey": null
},
v33 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "height",
  "storageKey": null
},
v34 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "filename",
  "storageKey": null
},
v35 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "origin",
  "storageKey": null
},
v36 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAtUnix",
  "storageKey": null
},
v37 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "retention",
  "storageKey": null
},
v38 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "metaJson",
  "storageKey": null
},
v39 = {
  "alias": null,
  "args": null,
  "concreteType": "BoardPostCloseState",
  "kind": "LinkedField",
  "name": "closed",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "closedBy",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "closedAtIso",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "successorId",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "summary",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v40 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "successionChainRootId",
  "storageKey": null
},
v41 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "chainDepth",
  "storageKey": null
},
v42 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "isSignal",
  "storageKey": null
},
v43 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/),
      (v4/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardTabPostsQuery",
    "selections": [
      {
        "alias": null,
        "args": (v5/*:: as any*/),
        "concreteType": "BoardPostsPage",
        "kind": "LinkedField",
        "name": "boardPosts",
        "plural": false,
        "selections": [
          (v6/*:: as any*/),
          (v7/*:: as any*/),
          (v8/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "BoardPost",
            "kind": "LinkedField",
            "name": "posts",
            "plural": true,
            "selections": [
              (v9/*:: as any*/),
              (v10/*:: as any*/),
              (v11/*:: as any*/),
              (v12/*:: as any*/),
              (v13/*:: as any*/),
              (v14/*:: as any*/),
              (v15/*:: as any*/),
              (v16/*:: as any*/),
              (v17/*:: as any*/),
              (v18/*:: as any*/),
              (v19/*:: as any*/),
              (v20/*:: as any*/),
              (v21/*:: as any*/),
              (v22/*:: as any*/),
              (v23/*:: as any*/),
              (v24/*:: as any*/),
              (v25/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "Attachment",
                "kind": "LinkedField",
                "name": "attachments",
                "plural": true,
                "selections": [
                  (v26/*:: as any*/),
                  (v27/*:: as any*/),
                  (v28/*:: as any*/),
                  (v29/*:: as any*/),
                  (v30/*:: as any*/),
                  (v31/*:: as any*/),
                  (v32/*:: as any*/),
                  (v33/*:: as any*/),
                  (v34/*:: as any*/),
                  (v35/*:: as any*/),
                  (v36/*:: as any*/),
                  (v37/*:: as any*/)
                ],
                "storageKey": null
              },
              (v38/*:: as any*/),
              (v39/*:: as any*/),
              (v40/*:: as any*/),
              (v41/*:: as any*/),
              (v42/*:: as any*/)
            ],
            "storageKey": null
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
    "argumentDefinitions": [
      (v4/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/),
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "BoardTabPostsQuery",
    "selections": [
      {
        "alias": null,
        "args": (v5/*:: as any*/),
        "concreteType": "BoardPostsPage",
        "kind": "LinkedField",
        "name": "boardPosts",
        "plural": false,
        "selections": [
          (v6/*:: as any*/),
          (v7/*:: as any*/),
          (v8/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "BoardPost",
            "kind": "LinkedField",
            "name": "posts",
            "plural": true,
            "selections": [
              (v9/*:: as any*/),
              (v10/*:: as any*/),
              (v11/*:: as any*/),
              (v12/*:: as any*/),
              (v13/*:: as any*/),
              (v14/*:: as any*/),
              (v15/*:: as any*/),
              (v16/*:: as any*/),
              (v17/*:: as any*/),
              (v18/*:: as any*/),
              (v19/*:: as any*/),
              (v20/*:: as any*/),
              (v21/*:: as any*/),
              (v22/*:: as any*/),
              (v23/*:: as any*/),
              (v24/*:: as any*/),
              (v25/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "Attachment",
                "kind": "LinkedField",
                "name": "attachments",
                "plural": true,
                "selections": [
                  (v26/*:: as any*/),
                  (v27/*:: as any*/),
                  (v28/*:: as any*/),
                  (v29/*:: as any*/),
                  (v30/*:: as any*/),
                  (v31/*:: as any*/),
                  (v32/*:: as any*/),
                  (v33/*:: as any*/),
                  (v34/*:: as any*/),
                  (v35/*:: as any*/),
                  (v36/*:: as any*/),
                  (v37/*:: as any*/),
                  (v43/*:: as any*/)
                ],
                "storageKey": null
              },
              (v38/*:: as any*/),
              (v39/*:: as any*/),
              (v40/*:: as any*/),
              (v41/*:: as any*/),
              (v42/*:: as any*/),
              (v43/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "830b302b801366b7f5be798faa51f323",
    "id": "853d4f3b09325040da976f0ba230fc3f5e7f9cdb830dc86ec5489f31f9f0f464",
    "metadata": {},
    "name": "BoardTabPostsQuery",
    "operationKind": "query",
    "text": "query BoardTabPostsQuery(\n  $sortBy: BoardSortOrder\n  $limit: Int\n  $signalOnly: Boolean\n  $excludeSystem: Boolean\n  $hearth: String\n) {\n  boardPosts(sortBy: $sortBy, limit: $limit, signalOnly: $signalOnly, excludeSystem: $excludeSystem, hearth: $hearth) {\n    hasMore\n    filteredOutCount\n    signalScanTruncated\n    posts {\n      postId\n      author\n      title\n      body\n      origin {\n        turnRef\n        source\n      }\n      hearth\n      postKind\n      visibility\n      audience {\n        __typename\n        ... on BoardAudienceTargets {\n          targets\n        }\n        ... on BoardAudienceBroadcast {\n          broadcast\n        }\n        ... on BoardAudienceThreadParticipants {\n          threadParticipants\n        }\n        ... on BoardAudienceDiscoverable {\n          discoverable\n        }\n      }\n      pinned\n      votes\n      currentVote\n      replyCount\n      createdAtIso\n      updatedAtIso\n      reactions {\n        emoji\n        count\n        reacted\n      }\n      supportedReactionEmojis\n      attachments {\n        attachmentId\n        sha256\n        url\n        mimeType\n        kind\n        bytes\n        width\n        height\n        filename\n        origin\n        createdAtUnix\n        retention\n        id\n      }\n      metaJson\n      closed {\n        closedBy\n        closedAtIso\n        successorId\n        summary\n      }\n      successionChainRootId\n      chainDepth\n      isSignal\n      id\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "257cd219467183d3b49d162afed94378";

export default node;
