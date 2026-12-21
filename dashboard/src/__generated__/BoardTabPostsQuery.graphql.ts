/**
 * @generated SignedSource<<50746023a41f99753067d65ba9da2bd7>>
 * @relayHash b3f05a5e28be1d352648650b5e6b1983
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 7a7e96733497ebef0023dd59fe477ffad7e17a50a52ad918eedc2034374c17ac

import { ConcreteRequest } from 'relay-runtime';
export type BoardAttachmentMediaKind = "AUDIO" | "DOCUMENT" | "IMAGE" | "VIDEO" | "%future added value";
export type BoardAttachmentOrigin = "CONNECTOR_INBOUND" | "MODEL_GENERATED" | "TOOL_CAPTURE" | "USER_UPLOAD" | "%future added value";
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
        readonly kind: BoardAttachmentMediaKind;
        readonly mimeType: string;
        readonly origin: BoardAttachmentOrigin;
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
    "alias": null,
    "args": [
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
    "concreteType": "BoardPostsPage",
    "kind": "LinkedField",
    "name": "boardPosts",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "hasMore",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "filteredOutCount",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "signalScanTruncated",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "BoardPost",
        "kind": "LinkedField",
        "name": "posts",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "postId",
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
            "name": "title",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "body",
            "storageKey": null
          },
          {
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
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "hearth",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "postKind",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "visibility",
            "storageKey": null
          },
          {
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
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "pinned",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "votes",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "currentVote",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "replyCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "createdAtIso",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "updatedAtIso",
            "storageKey": null
          },
          {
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
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "supportedReactionEmojis",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "BoardAttachment",
            "kind": "LinkedField",
            "name": "attachments",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "attachmentId",
                "storageKey": null
              },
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
                "name": "url",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "mimeType",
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
                "name": "bytes",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "width",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "height",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "filename",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "origin",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "createdAtUnix",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "retention",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "metaJson",
            "storageKey": null
          },
          {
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
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "isSignal",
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
    "selections": (v5/*:: as any*/),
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
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "b3f05a5e28be1d352648650b5e6b1983",
    "id": "7a7e96733497ebef0023dd59fe477ffad7e17a50a52ad918eedc2034374c17ac",
    "metadata": {},
    "name": "BoardTabPostsQuery",
    "operationKind": "query",
    "text": "query BoardTabPostsQuery(\n  $sortBy: BoardSortOrder\n  $limit: Int\n  $signalOnly: Boolean\n  $excludeSystem: Boolean\n  $hearth: String\n) {\n  boardPosts(sortBy: $sortBy, limit: $limit, signalOnly: $signalOnly, excludeSystem: $excludeSystem, hearth: $hearth) {\n    hasMore\n    filteredOutCount\n    signalScanTruncated\n    posts {\n      postId\n      author\n      title\n      body\n      origin {\n        turnRef\n        source\n      }\n      hearth\n      postKind\n      visibility\n      audience {\n        __typename\n        ... on BoardAudienceTargets {\n          targets\n        }\n        ... on BoardAudienceBroadcast {\n          broadcast\n        }\n        ... on BoardAudienceThreadParticipants {\n          threadParticipants\n        }\n        ... on BoardAudienceDiscoverable {\n          discoverable\n        }\n      }\n      pinned\n      votes\n      currentVote\n      replyCount\n      createdAtIso\n      updatedAtIso\n      reactions {\n        emoji\n        count\n        reacted\n      }\n      supportedReactionEmojis\n      attachments {\n        attachmentId\n        sha256\n        url\n        mimeType\n        kind\n        bytes\n        width\n        height\n        filename\n        origin\n        createdAtUnix\n        retention\n      }\n      metaJson\n      closed {\n        closedBy\n        closedAtIso\n        successorId\n        summary\n      }\n      isSignal\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "1252b208a1c04b49aa1d9966933f6e29";

export default node;
