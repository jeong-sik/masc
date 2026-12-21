/**
 * @generated SignedSource<<ce326e8ca01ff7374a93b1b1a05b44b9>>
 * @relayHash d712ec1465451287d059df3ed174c78b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID c392d9c46607a32993d4e69accfa135f1baebada786cc70dd58f273203e116c0

import { ConcreteRequest } from 'relay-runtime';
export type AttachmentMediaKind = "AUDIO" | "DOCUMENT" | "IMAGE" | "VIDEO" | "%future added value";
export type AttachmentOrigin = "CONNECTOR_INBOUND" | "MODEL_GENERATED" | "TOOL_CAPTURE" | "USER_UPLOAD" | "%future added value";
export type BoardPostKind = "AUTOMATION" | "HUMAN" | "SYSTEM" | "%future added value";
export type BoardVisibility = "DIRECT" | "INTERNAL" | "PUBLIC" | "UNLISTED" | "%future added value";
export type BoardVoteDirection = "DOWN" | "UP" | "%future added value";
export type BoardTabPostQuery$variables = {
  commentFocus?: string | null | undefined;
  commentLimit?: number | null | undefined;
  commentOffset?: number | null | undefined;
  id: string;
  includeContext: boolean;
};
export type BoardTabPostQuery$data = {
  readonly boardPost: {
    readonly __typename: "BoardPostFound";
    readonly commentContext?: ReadonlyArray<{
      readonly comment: {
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
        readonly commentId: string;
        readonly content: string;
        readonly createdAtIso: string;
        readonly currentVote: BoardVoteDirection | null | undefined;
        readonly parentId: string | null | undefined;
        readonly postId: string;
        readonly reactions: ReadonlyArray<{
          readonly count: number;
          readonly emoji: string;
          readonly reacted: boolean;
        }>;
        readonly votes: number;
      };
    }>;
    readonly commentPage: {
      readonly nextOffset: number | null | undefined;
      readonly offset: number;
      readonly returned: number;
      readonly total: number;
    };
    readonly comments: ReadonlyArray<{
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
      readonly commentId: string;
      readonly content: string;
      readonly createdAtIso: string;
      readonly currentVote: BoardVoteDirection | null | undefined;
      readonly parentId: string | null | undefined;
      readonly postId: string;
      readonly reactions: ReadonlyArray<{
        readonly count: number;
        readonly emoji: string;
        readonly reacted: boolean;
      }>;
      readonly votes: number;
    }>;
    readonly post: {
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
    };
  } | {
    readonly __typename: "BoardPostInvalidPage";
    readonly detail: string;
  } | {
    readonly __typename: "BoardPostNotFound";
    readonly postId: string;
  } | {
    readonly __typename: "BoardPostUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type BoardTabPostQuery = {
  response: BoardTabPostQuery$data;
  variables: BoardTabPostQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "commentFocus"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "commentLimit"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "commentOffset"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "id"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "includeContext"
},
v5 = [
  {
    "kind": "Variable",
    "name": "commentFocus",
    "variableName": "commentFocus"
  },
  {
    "kind": "Variable",
    "name": "commentLimit",
    "variableName": "commentLimit"
  },
  {
    "kind": "Variable",
    "name": "commentOffset",
    "variableName": "commentOffset"
  },
  {
    "kind": "Variable",
    "name": "id",
    "variableName": "id"
  }
],
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postId",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "author",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "body",
  "storageKey": null
},
v11 = {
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
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "hearth",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "postKind",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "visibility",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "audience",
  "plural": false,
  "selections": [
    (v6/*:: as any*/),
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
v16 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "pinned",
  "storageKey": null
},
v17 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "votes",
  "storageKey": null
},
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "currentVote",
  "storageKey": null
},
v19 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "replyCount",
  "storageKey": null
},
v20 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAtIso",
  "storageKey": null
},
v21 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "updatedAtIso",
  "storageKey": null
},
v22 = {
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
v23 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "supportedReactionEmojis",
  "storageKey": null
},
v24 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "attachmentId",
  "storageKey": null
},
v25 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "sha256",
  "storageKey": null
},
v26 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "url",
  "storageKey": null
},
v27 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "mimeType",
  "storageKey": null
},
v28 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v29 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bytes",
  "storageKey": null
},
v30 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "width",
  "storageKey": null
},
v31 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "height",
  "storageKey": null
},
v32 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "filename",
  "storageKey": null
},
v33 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "origin",
  "storageKey": null
},
v34 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "createdAtUnix",
  "storageKey": null
},
v35 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "retention",
  "storageKey": null
},
v36 = {
  "alias": null,
  "args": null,
  "concreteType": "Attachment",
  "kind": "LinkedField",
  "name": "attachments",
  "plural": true,
  "selections": [
    (v24/*:: as any*/),
    (v25/*:: as any*/),
    (v26/*:: as any*/),
    (v27/*:: as any*/),
    (v28/*:: as any*/),
    (v29/*:: as any*/),
    (v30/*:: as any*/),
    (v31/*:: as any*/),
    (v32/*:: as any*/),
    (v33/*:: as any*/),
    (v34/*:: as any*/),
    (v35/*:: as any*/)
  ],
  "storageKey": null
},
v37 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "metaJson",
  "storageKey": null
},
v38 = {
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
v39 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "isSignal",
  "storageKey": null
},
v40 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "commentId",
  "storageKey": null
},
v41 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "parentId",
  "storageKey": null
},
v42 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "content",
  "storageKey": null
},
v43 = [
  (v40/*:: as any*/),
  (v7/*:: as any*/),
  (v41/*:: as any*/),
  (v8/*:: as any*/),
  (v42/*:: as any*/),
  (v20/*:: as any*/),
  (v17/*:: as any*/),
  (v18/*:: as any*/),
  (v22/*:: as any*/),
  (v36/*:: as any*/),
  (v15/*:: as any*/)
],
v44 = {
  "alias": null,
  "args": null,
  "concreteType": "BoardCommentPageInfo",
  "kind": "LinkedField",
  "name": "commentPage",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "offset",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "returned",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "total",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "nextOffset",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v45 = {
  "kind": "InlineFragment",
  "selections": [
    (v7/*:: as any*/)
  ],
  "type": "BoardPostNotFound",
  "abstractKey": null
},
v46 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v47 = {
  "kind": "InlineFragment",
  "selections": (v46/*:: as any*/),
  "type": "BoardPostInvalidPage",
  "abstractKey": null
},
v48 = {
  "kind": "InlineFragment",
  "selections": (v46/*:: as any*/),
  "type": "BoardPostUnavailable",
  "abstractKey": null
},
v49 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v50 = {
  "alias": null,
  "args": null,
  "concreteType": "Attachment",
  "kind": "LinkedField",
  "name": "attachments",
  "plural": true,
  "selections": [
    (v24/*:: as any*/),
    (v25/*:: as any*/),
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
    (v49/*:: as any*/)
  ],
  "storageKey": null
},
v51 = [
  (v40/*:: as any*/),
  (v7/*:: as any*/),
  (v41/*:: as any*/),
  (v8/*:: as any*/),
  (v42/*:: as any*/),
  (v20/*:: as any*/),
  (v17/*:: as any*/),
  (v18/*:: as any*/),
  (v22/*:: as any*/),
  (v50/*:: as any*/),
  (v15/*:: as any*/),
  (v49/*:: as any*/)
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
    "name": "BoardTabPostQuery",
    "selections": [
      {
        "alias": null,
        "args": (v5/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "boardPost",
        "plural": false,
        "selections": [
          (v6/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardPost",
                "kind": "LinkedField",
                "name": "post",
                "plural": false,
                "selections": [
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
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
                  (v36/*:: as any*/),
                  (v37/*:: as any*/),
                  (v38/*:: as any*/),
                  (v39/*:: as any*/)
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardComment",
                "kind": "LinkedField",
                "name": "comments",
                "plural": true,
                "selections": (v43/*:: as any*/),
                "storageKey": null
              },
              (v44/*:: as any*/),
              {
                "condition": "includeContext",
                "kind": "Condition",
                "passingValue": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "BoardCommentContextItem",
                    "kind": "LinkedField",
                    "name": "commentContext",
                    "plural": true,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "BoardComment",
                        "kind": "LinkedField",
                        "name": "comment",
                        "plural": false,
                        "selections": (v43/*:: as any*/),
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  }
                ]
              }
            ],
            "type": "BoardPostFound",
            "abstractKey": null
          },
          (v45/*:: as any*/),
          (v47/*:: as any*/),
          (v48/*:: as any*/)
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
      (v3/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v0/*:: as any*/),
      (v4/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "BoardTabPostQuery",
    "selections": [
      {
        "alias": null,
        "args": (v5/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "boardPost",
        "plural": false,
        "selections": [
          (v6/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardPost",
                "kind": "LinkedField",
                "name": "post",
                "plural": false,
                "selections": [
                  (v7/*:: as any*/),
                  (v8/*:: as any*/),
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
                  (v50/*:: as any*/),
                  (v37/*:: as any*/),
                  (v38/*:: as any*/),
                  (v39/*:: as any*/),
                  (v49/*:: as any*/)
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "BoardComment",
                "kind": "LinkedField",
                "name": "comments",
                "plural": true,
                "selections": (v51/*:: as any*/),
                "storageKey": null
              },
              (v44/*:: as any*/),
              {
                "condition": "includeContext",
                "kind": "Condition",
                "passingValue": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "BoardCommentContextItem",
                    "kind": "LinkedField",
                    "name": "commentContext",
                    "plural": true,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "BoardComment",
                        "kind": "LinkedField",
                        "name": "comment",
                        "plural": false,
                        "selections": (v51/*:: as any*/),
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  }
                ]
              }
            ],
            "type": "BoardPostFound",
            "abstractKey": null
          },
          (v45/*:: as any*/),
          (v47/*:: as any*/),
          (v48/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "d712ec1465451287d059df3ed174c78b",
    "id": "c392d9c46607a32993d4e69accfa135f1baebada786cc70dd58f273203e116c0",
    "metadata": {},
    "name": "BoardTabPostQuery",
    "operationKind": "query",
    "text": "query BoardTabPostQuery(\n  $id: String!\n  $commentLimit: Int\n  $commentOffset: Int\n  $commentFocus: String\n  $includeContext: Boolean!\n) {\n  boardPost(id: $id, commentLimit: $commentLimit, commentOffset: $commentOffset, commentFocus: $commentFocus) {\n    __typename\n    ... on BoardPostFound {\n      post {\n        postId\n        author\n        title\n        body\n        origin {\n          turnRef\n          source\n        }\n        hearth\n        postKind\n        visibility\n        audience {\n          __typename\n          ... on BoardAudienceTargets {\n            targets\n          }\n          ... on BoardAudienceBroadcast {\n            broadcast\n          }\n          ... on BoardAudienceThreadParticipants {\n            threadParticipants\n          }\n          ... on BoardAudienceDiscoverable {\n            discoverable\n          }\n        }\n        pinned\n        votes\n        currentVote\n        replyCount\n        createdAtIso\n        updatedAtIso\n        reactions {\n          emoji\n          count\n          reacted\n        }\n        supportedReactionEmojis\n        attachments {\n          attachmentId\n          sha256\n          url\n          mimeType\n          kind\n          bytes\n          width\n          height\n          filename\n          origin\n          createdAtUnix\n          retention\n          id\n        }\n        metaJson\n        closed {\n          closedBy\n          closedAtIso\n          successorId\n          summary\n        }\n        isSignal\n        id\n      }\n      comments {\n        commentId\n        postId\n        parentId\n        author\n        content\n        createdAtIso\n        votes\n        currentVote\n        reactions {\n          emoji\n          count\n          reacted\n        }\n        attachments {\n          attachmentId\n          sha256\n          url\n          mimeType\n          kind\n          bytes\n          width\n          height\n          filename\n          origin\n          createdAtUnix\n          retention\n          id\n        }\n        audience {\n          __typename\n          ... on BoardAudienceTargets {\n            targets\n          }\n          ... on BoardAudienceBroadcast {\n            broadcast\n          }\n          ... on BoardAudienceThreadParticipants {\n            threadParticipants\n          }\n          ... on BoardAudienceDiscoverable {\n            discoverable\n          }\n        }\n        id\n      }\n      commentPage {\n        offset\n        returned\n        total\n        nextOffset\n      }\n      commentContext @include(if: $includeContext) {\n        comment {\n          commentId\n          postId\n          parentId\n          author\n          content\n          createdAtIso\n          votes\n          currentVote\n          reactions {\n            emoji\n            count\n            reacted\n          }\n          attachments {\n            attachmentId\n            sha256\n            url\n            mimeType\n            kind\n            bytes\n            width\n            height\n            filename\n            origin\n            createdAtUnix\n            retention\n            id\n          }\n          audience {\n            __typename\n            ... on BoardAudienceTargets {\n              targets\n            }\n            ... on BoardAudienceBroadcast {\n              broadcast\n            }\n            ... on BoardAudienceThreadParticipants {\n              threadParticipants\n            }\n            ... on BoardAudienceDiscoverable {\n              discoverable\n            }\n          }\n          id\n        }\n      }\n    }\n    ... on BoardPostNotFound {\n      postId\n    }\n    ... on BoardPostInvalidPage {\n      detail\n    }\n    ... on BoardPostUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "febd2d2fe55269343039b4d6843ceaa8";

export default node;
